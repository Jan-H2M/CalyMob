const crypto = require('node:crypto');
const { onCall, HttpsError } = require('firebase-functions/v2/https');
const admin = require('firebase-admin');
const {
  REGION,
  buildDomainError,
  buildEpcQrPayload,
  buildInvalidInputError,
  getClubRef,
  mapErrorToHttps,
} = require('../boutique/shared');
const {
  buildEmailRouting,
  logEmailHistoryAndCommunication,
  renderCommunicationTemplate,
  resolveCommunicationTemplate,
} = require('../utils/communicationTemplates');
const { sendEmailWithConfig } = require('../utils/emailDelivery');
const { memberFirstName, memberLastName } = require('../utils/memberName');

function resolveDisplayName(member) {
  const first = memberFirstName(member);
  const last = memberLastName(member);
  const display = String(member.displayName || member.display_name || '').trim();
  return display || [first, last].join(' ').trim() || 'Membre';
}

function resolveLifrasId(member, uid) {
  const candidate = member.lifras_id || member.licence_lifras || member.lifrasId || '';
  const digits = String(candidate).replace(/\D/g, '');
  if (digits) return digits;
  return `MID${String(uid || '').replace(/[^a-zA-Z0-9]/g, '').substring(0, 8).toUpperCase()}`;
}

const CATEGORY_PAIRS = [
  ['membre_1ere', 'membre_2e'],
  ['instructeur_oa', 'instructeur_2e'],
];

function maySelectTariff(current, requested) {
  return current === requested || CATEGORY_PAIRS.some(
    (pair) => pair.includes(current) && pair.includes(requested),
  );
}

function resolvePrice(tariff, period) {
  return period === 'sept_dec' ? tariff.price_sept_dec : tariff.price_jan_dec;
}

// Tariffs are decided every September for the next calendar year, so
// season.start_year is the year being paid for (tariff 2027 opens in September
// 2026). A member who joins between September and December before that year pays
// the extended price once; everyone else pays the calendar-year price.
function resolveEligiblePeriod(member, season, policy) {
  if (member.membership_period === 'jan_dec') {
    return { period: 'jan_dec', periodReason: 'assigned_standard' };
  }
  const openingYear = Number(season.start_year) - 1;
  const firstSeptember = `${openingYear}-09-01`;
  const lastDecember = `${openingYear}-12-31`;
  const configured = policy.septDecStartDate;
  const cutoff = typeof configured === 'string' && calendarDate(configured) === configured
    && configured >= firstSeptember && configured <= lastDecember
    ? configured : firstSeptember;
  const joined = calendarDate(member.date_adhesion) || calendarDate(member.date_inscription);
  if (policy.septDecEnabled !== false && joined && joined >= cutoff && joined <= lastDecember) {
    return { period: 'sept_dec', periodReason: 'eligible_join_date' };
  }
  return {
    period: 'jan_dec',
    periodReason: member.membership_period === 'sept_dec'
      ? 'assigned_extended_not_eligible' : 'standard_policy',
  };
}

// Both periods end together, on 31 January after the year being paid for.
function resolveValidityUntil(startYear) {
  return admin.firestore.Timestamp.fromDate(new Date(Date.UTC(startYear + 1, 0, 31, 12, 0, 0)));
}

async function resolveClubBankSettings(clubRef, transaction) {
  const [bankSnap, generalSnap, clubInfoSnap] = await Promise.all([
    transaction.get(clubRef.collection('settings').doc('bank')),
    transaction.get(clubRef.collection('settings').doc('general')),
    transaction.get(clubRef.collection('settings').doc('club_info')),
  ]);

  const bank = bankSnap.exists ? bankSnap.data() : {};
  const general = generalSnap.exists ? generalSnap.data() : {};
  const clubInfo = clubInfoSnap.exists ? clubInfoSnap.data() : {};

  const iban = String(
    clubInfo.iban ||
      bank.iban ||
      process.env.CLUB_IBAN ||
      '',
  ).replace(/\s/g, '').toUpperCase();
  const beneficiary = String(
    clubInfo.beneficiaryName ||
      clubInfo.beneficiary ||
      bank.beneficiaryName ||
      general.clubName ||
      'Calypso',
  ).trim();

  if (!iban || !beneficiary) {
    throw buildInvalidInputError('INVALID_INPUT', {
      missing: !iban ? 'settings.bank.iban|settings.club_info.iban|env.CLUB_IBAN' : 'beneficiaryName',
    });
  }

  return { iban, beneficiary };
}

async function resolveClubEmailSettings(clubRef) {
  const [emailSnap, generalSnap] = await Promise.all([
    clubRef.collection('settings').doc('email_config').get(),
    clubRef.collection('settings').doc('general').get(),
  ]);

  const emailConfig = emailSnap.exists ? emailSnap.data() : {};
  const general = generalSnap.exists ? generalSnap.data() : {};
  const provider = emailConfig.provider || 'resend';
  const hasPrimaryGmail = provider === 'gmail'
    && emailConfig.gmail?.clientId
    && emailConfig.gmail?.clientSecret
    && emailConfig.gmail?.refreshToken
    && emailConfig.gmail?.fromEmail;
  const hasPrimaryResend = provider !== 'gmail'
    && emailConfig.resend?.apiKey
    && emailConfig.resend?.fromEmail;
  const hasFallback = emailConfig.deliveryFallback?.enabled === true
    && emailConfig.deliveryFallback.provider
    && emailConfig.deliveryFallback.provider !== provider;

  if (!hasPrimaryGmail && !hasPrimaryResend && !hasFallback) {
    throw buildDomainError(
      'EMAIL_NOT_CONFIGURED',
      'La configuration email du club est manquante.',
    );
  }

  const clubName = general.clubName || 'Calypso';
  return {
    emailConfig,
    provider,
    apiKey: emailConfig.resend?.apiKey || '',
    fromEmail: emailConfig.resend?.fromEmail || emailConfig.gmail?.fromEmail || 'onboarding@resend.dev',
    fromName: emailConfig.resend?.fromName || emailConfig.gmail?.fromName || clubName,
    clubName,
    logoUrl: general.logoUrl || '',
  };
}

function formatAmount(amount) {
  return `${Number(amount || 0).toFixed(2).replace('.', ',')} €`;
}

async function sendCotisationPaymentEmail({
  clubRef,
  clubId,
  member,
  displayName,
  paymentRef,
  season,
  period,
  tariff,
  amount,
  communication,
  bankSettings,
  qrDataUrl,
  authorizeDelivery,
}) {
  const recipientEmail = String(member.email || '').trim();
  if (!recipientEmail) {
    throw buildDomainError('EMAIL_MISSING', 'Votre fiche membre ne contient pas d’adresse email.');
  }

  const emailSettings = await resolveClubEmailSettings(clubRef);
  const periodLabel = period === 'sept_dec'
    ? 'Nouveau membre · Septembre à décembre année suivante'
    : 'Janvier à décembre';
  const templateType = 'membership_payment';
  const templateData = {
    recipientName: displayName,
    clubName: emailSettings.clubName,
    seasonLabel: season.label || season.start_year,
    tariffLabel: tariff.label,
    periodLabel,
    amount,
    amountFormatted: formatAmount(amount),
    communication,
    iban: bankSettings.iban,
    beneficiary: bankSettings.beneficiary,
    logoUrl: emailSettings.logoUrl,
    qrCodeImage: 'cid:qrcode',
  };
  const resolvedTemplate = await resolveCommunicationTemplate(clubRef.firestore, clubId, templateType, 'allow_system_seed');
  const { subject, html } = renderCommunicationTemplate(resolvedTemplate.template, templateData);
  const qrBase64 = String(qrDataUrl || '').replace(/^data:image\/png;base64,/, '');
  const entityLabel = `Cotisation ${season.label || season.start_year}`;
  const routing = buildEmailRouting(emailSettings.emailConfig, {
    clubId,
    entityType: 'payment',
    entityId: paymentRef.id,
    entityLabel,
    recipientEmail,
    recipientName: displayName,
  });
  const configuredFromName = emailSettings.provider === 'gmail'
    ? (emailSettings.emailConfig.gmail?.fromName || emailSettings.clubName)
    : (emailSettings.emailConfig.resend?.fromName || emailSettings.clubName);
  if (authorizeDelivery && !await authorizeDelivery()) return null;

  const result = await sendEmailWithConfig(emailSettings.emailConfig, {
    to: recipientEmail,
    subject,
    html,
    attachments: [
      {
        filename: 'cotisation-qrcode.png',
        content: qrBase64,
        content_id: 'qrcode',
      },
    ],
    replyTo: routing.replyToAddress || undefined,
    replyToName: configuredFromName,
    headers: routing.headers,
  });
  const usedProviderConfig = result.provider === 'gmail'
    ? (emailSettings.emailConfig.gmail || {})
    : (emailSettings.emailConfig.resend || {});

  const now = admin.firestore.Timestamp.now();
  await Promise.all([
    paymentRef.update({
      email_sent_at: now,
      email_sending_until: null,
      email_handoff_started_at: null,
      email_status: 'sent',
      email_resend_id: result.provider === 'resend' ? result.messageId || null : null,
      email_gmail_id: result.provider === 'gmail' ? result.messageId || null : null,
      updated_at: now,
    }),
    logEmailHistoryAndCommunication(clubRef.firestore, clubId, {
      recipientEmail,
      recipientName: displayName,
      htmlContent: html,
      sendType: 'automated',
      provider: result.provider,
      providerThreadId: result.providerThreadId || null,
      fallbackUsed: result.fallbackUsed === true,
      attemptedProviders: result.attemptedProviders || null,
      primaryProvider: result.primaryProvider || null,
      fallbackProvider: result.fallbackProvider || null,
      primaryError: result.primaryError || null,
      replyKey: routing.replyKey,
      replyToAddress: routing.replyToAddress,
      fromEmail: usedProviderConfig.fromEmail || null,
      fromName: usedProviderConfig.fromName || emailSettings.clubName,
      emailType: 'membership_payment',
      templateId: resolvedTemplate.template.id,
      templateName: resolvedTemplate.template.name,
      templateType: 'membership_payment',
      createdAt: now,
      sentAt: now,
      type: 'cotisation_payment',
      to: recipientEmail,
      subject,
      amount,
      paymentId: paymentRef.id,
      entityType: 'payment',
      entityId: paymentRef.id,
      entityLabel,
      messageId: result.messageId || null,
      resendId: result.provider === 'resend' ? result.messageId || null : null,
      gmailMessageId: result.provider === 'gmail' ? result.messageId || null : null,
      status: 'sent',
    }, {
      entityType: 'payment',
      entityId: paymentRef.id,
      entityLabel,
      templateId: resolvedTemplate.template.id,
      templateName: resolvedTemplate.template.name,
      templateType: 'membership_payment',
      triggerName: 'membership_payment',
      sendType: 'automated',
    }),
  ]);

  return now;
}

exports.sendCotisationPaymentEmail = sendCotisationPaymentEmail;

const EMAIL_CLAIM_MS = 120_000;
const EMAIL_RESEND_COOLDOWN_MS = 30_000;
const brusselsDate = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Europe/Brussels', year: 'numeric', month: '2-digit', day: '2-digit',
});

function calendarDate(value) {
  if (!value) return null;
  if (typeof value === 'string') {
    const localDate = value.match(/^(\d{2})\/(\d{2})\/(\d{4})$/);
    if (localDate) value = `${localDate[3]}-${localDate[2]}-${localDate[1]}`;
  }
  const date = value.toDate?.() || new Date(value);
  return Number.isFinite(date.getTime()) ? brusselsDate.format(date) : null;
}

function paymentResponse(paymentId, data, alreadyExists, emailDelivery) {
  return {
    paymentId,
    status: data.status,
    period: data.period,
    alreadyExists,
    emailDelivery,
    orderNumber: data.payment_communication,
    paymentCommunication: data.payment_communication,
    amount: data.amount,
    iban: data.iban || null,
    beneficiary: data.beneficiary || null,
    epcPayload: data.epcPayload || null,
    qrDataUrl: data.qrDataUrl || null,
    validityUntil: data.validity_until?.toDate?.().toISOString() || null,
    emailSentAt: data.email_sent_at?.toDate?.().toISOString() || null,
  };
}

async function readPaymentContext(clubRef, uid, transaction) {
  const [memberSnap, activeSeason, policy] = await Promise.all([
    transaction.get(clubRef.collection('members').doc(uid)),
    transaction.get(clubRef.collection('membership_seasons').where('is_active', '==', true).limit(2)),
    transaction.get(clubRef.collection('settings').doc('cotisation_policy')),
  ]);
  if (!memberSnap.exists) throw buildDomainError('MEMBER_NOT_FOUND', 'Membre introuvable');
  if (activeSeason.docs.length !== 1) {
    throw buildDomainError('SEASON_NOT_FOUND', 'La saison de cotisation active doit être configurée.');
  }
  const member = memberSnap.data();
  const seasonDoc = activeSeason.docs[0];
  const season = seasonDoc.data();
  const startYear = Number(season.start_year);
  if (!Number.isInteger(startYear) || startYear < 2000 || startYear > 9997) {
    throw buildDomainError('SEASON_NOT_FOUND', 'L’année de la saison de cotisation est invalide.');
  }
  const eligibility = resolveEligiblePeriod(member, season, policy.data() || {});
  return { member, seasonId: seasonDoc.id, season, startYear, ...eligibility };
}

async function readSeasonPayments(payments, uid, seasonId, transaction) {
  const [current, legacy] = await Promise.all([
    transaction.get(payments.where('memberId', '==', uid)),
    transaction.get(payments.where('member_id', '==', uid)),
  ]);
  const records = [...new Map([...current.docs, ...legacy.docs]
    .map((payment) => [payment.id, payment])).values()]
    .filter((payment) => (payment.get('seasonId') || payment.get('season_id')) === seasonId);
  if (records.some((payment) => (payment.get('memberId') && payment.get('memberId') !== uid) ||
      (payment.get('member_id') && payment.get('member_id') !== uid))) {
    throw new HttpsError('failed-precondition', 'Contactez le club pour vérifier les paiements déjà enregistrés.');
  }
  return records;
}

function isAlreadyCovered(member, validityUntil, seasonPayments) {
  const currentValidity = calendarDate(member.cotisation_validite);
  return Boolean(currentValidity && currentValidity >= calendarDate(validityUntil))
    || seasonPayments.some((payment) => payment.get('status') === 'paid');
}

function pendingConflict(pending, period) {
  return pending.length > 1 || (pending.length === 1 && pending[0].get('period') !== period);
}

const REFERENCE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const REFERENCE_LENGTH = 10;

async function findAvailableReferenceToken(clubRef, payments, transaction) {
  const reservations = clubRef.collection('cotisation_reference_tokens');
  for (let attempt = 0; attempt < 8; attempt += 1) {
    const token = Array.from({ length: REFERENCE_LENGTH },
      () => REFERENCE_ALPHABET[crypto.randomInt(REFERENCE_ALPHABET.length)]).join('');
    const reservationRef = reservations.doc(token);
    const [reservation, existing] = await Promise.all([
      transaction.get(reservationRef),
      transaction.get(payments.where('reference_token', '==', token).limit(1)),
    ]);
    if (!reservation.exists && existing.empty) return { token, reservationRef };
  }
  throw new HttpsError('unavailable', 'Impossible de réserver une référence de cotisation. Réessayez.');
}

async function authorizeEmailHandoff(db, paymentRef, emailClaimUntil) {
  return db.runTransaction(async (transaction) => {
    const payment = await transaction.get(paymentRef);
    if (payment.get('status') !== 'awaiting_payment') return false;

    const now = admin.firestore.Timestamp.now();
    const claimExpiry = payment.get('email_sending_until')?.toMillis();
    if (claimExpiry !== emailClaimUntil.toMillis() || claimExpiry <= now.toMillis()) {
      throw new HttpsError('unavailable', 'La demande d’email a expiré. Réessayez.');
    }
    transaction.update(paymentRef, { email_handoff_started_at: now });
    return true;
  });
}

async function preparePayment(db, clubId, uid, requestData) {
  const clubRef = getClubRef(db, clubId);
  const payments = clubRef.collection('cotisation_payments');
  return db.runTransaction(async (transaction) => {
    const { member, seasonId, season, startYear, period } = await readPaymentContext(clubRef, uid, transaction);
    if ((requestData?.period != null && requestData.period !== period)
        || (requestData?.seasonId != null && requestData.seasonId !== seasonId)) {
      throw new HttpsError('failed-precondition', 'La période de cotisation a changé. Ouvrez à nouveau cet écran.',
        { code: 'COTISATION_PERIOD_NOT_ELIGIBLE' });
    }
    const seasonPayments = await readSeasonPayments(payments, uid, seasonId, transaction);
    const validityUntil = resolveValidityUntil(startYear);
    const explicitTariff = requestData?.tariffCode;
    if (explicitTariff != null && (typeof explicitTariff !== 'string' || !explicitTariff.trim())) {
      throw new HttpsError('invalid-argument', 'Type de membre invalide.');
    }
    const tariffCode = explicitTariff?.trim() || member.membership_category_code;
    if (explicitTariff && !maySelectTariff(member.membership_category_code, tariffCode)) {
      throw new HttpsError('permission-denied', 'Ce changement de catégorie n’est pas autorisé.');
    }
    if (!tariffCode) throw buildDomainError('MEMBERSHIP_CATEGORY_MISSING', 'Type de membre manquant');
    const tariffs = Array.isArray(season.tariffs) ? season.tariffs : [];
    const tariff = tariffs.find((entry) => entry?.code === tariffCode);
    if (!tariff) throw buildDomainError('TARIFF_NOT_FOUND', 'Tarif de cotisation introuvable');
    const fullAmount = resolvePrice(tariff, period);
    if (!Number.isFinite(fullAmount) || fullAmount <= 0 || Math.abs(fullAmount * 100 - Math.round(fullAmount * 100)) > 1e-6) {
      throw buildDomainError('TARIFF_UNAVAILABLE', 'Aucun montant disponible pour cette période');
    }
    const paid = seasonPayments.filter((payment) => payment.get('status') === 'paid');
    const covered = isAlreadyCovered(member, validityUntil, seasonPayments);
    if (!explicitTariff && covered) {
      return { response: { status: 'already_covered', emailDelivery: 'not_sent', period } };
    }
    if (paid.some((payment) => payment.get('period') !== period ||
        typeof payment.get('bank_transaction_id') !== 'string' || !payment.get('bank_transaction_id') ||
        !Number.isFinite(payment.get('amount')) || payment.get('amount') <= 0)) {
      throw new HttpsError('failed-precondition', 'Contactez le club pour vérifier les paiements déjà enregistrés.');
    }
    const receiptIds = paid.map((payment) => payment.get('bank_transaction_id'));
    if (new Set(receiptIds).size !== receiptIds.length || receiptIds.some((id) => id.includes('/'))) {
      throw new HttpsError('failed-precondition', 'Contactez le club pour vérifier les paiements déjà enregistrés.');
    }
    for (const payment of paid) {
      const id = payment.get('bank_transaction_id');
      const [legacyReceipt, canonicalReceipt] = await Promise.all([
        transaction.get(clubRef.collection('transactions_bancaires').doc(id)),
        transaction.get(clubRef.collection('bank_transactions').doc(id)),
      ]);
      if ([legacyReceipt, canonicalReceipt].some((receipt) => !receipt.exists ||
          receipt.get('cotisation_payment_id') !== payment.id || receipt.get('devise') !== 'EUR' ||
          (receipt.get('statut') && receipt.get('statut') !== 'accepte') ||
          !Number.isFinite(receipt.get('montant')) ||
          Math.round(receipt.get('montant') * 100) !== Math.round(payment.get('amount') * 100) ||
          !Array.isArray(receipt.get('matched_entities')) ||
          (receipt.get('matched_entities').length !== 1 ||
            receipt.get('matched_entities')[0].entity_type !== 'member' || receipt.get('matched_entities')[0].entity_id !== uid))) {
        throw new HttpsError('failed-precondition', 'Contactez le club pour vérifier les paiements déjà enregistrés.');
      }
    }
    if (covered && paid.length === 0) {
      if (tariffCode === member.membership_category_code) {
        return { response: { status: 'already_covered', emailDelivery: 'not_sent', period } };
      }
      throw new HttpsError('failed-precondition', 'Contactez le club pour vérifier le montant déjà payé.');
    }
    const pending = seasonPayments.filter((payment) => payment.get('status') === 'awaiting_payment');
    if (pendingConflict(pending, period)) {
      throw new HttpsError('failed-precondition', 'Une demande de cotisation doit être vérifiée par le club.');
    }
    const paidCents = paid.reduce((sum, payment) => sum + Math.round(payment.get('amount') * 100), 0);
    const amountCents = Math.round(fullAmount * 100) - paidCents;
    const expectedPending = requestData?.observedPendingPaymentId;
    if (Object.hasOwn(requestData || {}, 'observedPendingPaymentId') &&
        expectedPending !== (pending[0]?.id || null)) {
      throw new HttpsError('failed-precondition', 'La demande a changé. Vérifiez à nouveau les informations.');
    }
    if (Object.hasOwn(requestData || {}, 'observedPaidPaymentIds')) {
      const observed = requestData.observedPaidPaymentIds;
      const actual = paid.map((entry) => entry.id).sort();
      if (!Array.isArray(observed) || observed.some((id) => typeof id !== 'string') ||
          JSON.stringify([...observed].sort()) !== JSON.stringify(actual)) {
        throw new HttpsError('failed-precondition', 'Les paiements ont changé. Vérifiez à nouveau les informations.');
      }
    }
    const alreadyPaidThisCategory = paid.some((payment) => payment.get('tariff_code') === tariffCode);
    if (requestData?.cancelPending === true) {
      if (amountCents !== 0 || !alreadyPaidThisCategory || tariffCode !== member.membership_category_code) {
        throw new HttpsError('failed-precondition', 'La demande ne peut pas être annulée. Contactez le club.');
      }
      const outstanding = pending[0];
      if (outstanding) {
        const now = admin.firestore.Timestamp.now();
        if (outstanding.get('email_sending_until')?.toMillis() > now.toMillis()) {
          throw new HttpsError('unavailable', 'Un email est en cours d’envoi. Réessayez dans quelques instants.');
        }
        transaction.update(outstanding.ref, { status: 'superseded', superseded_by: null, updated_at: now });
        return { response: { status: 'cancelled_pending', emailDelivery: 'not_sent', period } };
      }
      return { response: { status: 'already_covered', emailDelivery: 'not_sent', period } };
    }
    if (amountCents <= 0 || (paid.length > 0 && alreadyPaidThisCategory)) {
      if (amountCents === 0 && alreadyPaidThisCategory && !pending.length) {
        return { response: { status: 'already_covered', emailDelivery: 'not_sent', period } };
      }
      throw new HttpsError('failed-precondition', 'Contactez le club pour examiner votre changement de catégorie.');
    }
    if (Object.hasOwn(requestData || {}, 'expectedAmountCents') && requestData.expectedAmountCents !== amountCents) {
      throw new HttpsError('failed-precondition', 'Le montant a changé. Vérifiez à nouveau les informations.');
    }
    const amount = amountCents / 100;
    if (season.payment_status !== 'open') {
      throw buildDomainError('COTISATION_CLOSED',
        season.payment_message || 'Les cotisations ne sont pas ouvertes pour le moment.');
    }
    const obligationId = crypto.createHash('sha256')
      .update(JSON.stringify([clubId, uid, seasonId, period])).digest('hex').toUpperCase();
    const oldPayment = pending[0];
    const now = admin.firestore.Timestamp.now();
    const emailClaimUntil = admin.firestore.Timestamp.fromMillis(now.toMillis() + EMAIL_CLAIM_MS);
    const displayName = resolveDisplayName(member);
    const replacing = oldPayment && explicitTariff && oldPayment.get('tariff_code') !== tariffCode;
    if (replacing && oldPayment.get('email_sending_until')?.toMillis() > now.toMillis()) {
      throw new HttpsError('unavailable', 'Un email est en cours d’envoi. Réessayez dans quelques instants.');
    }
    const existing = replacing ? null : (oldPayment || await transaction.get(payments.doc(obligationId)));
    if (existing?.exists && existing.get('status') === 'awaiting_payment') {
      const data = existing.data();
      const recordedPaid = data.previously_paid_amount ?? 0;
      if ((data.tariff_code && data.tariff_code !== tariffCode) || data.period !== period ||
          !Number.isFinite(data.amount) || Math.round(data.amount * 100) !== amountCents ||
          !Number.isFinite(recordedPaid) || Math.round(recordedPaid * 100) !== paidCents) {
        throw new HttpsError('failed-precondition', 'La demande de paiement doit être vérifiée par le club.');
      }
      if (data.email_sending_until?.toMillis() > now.toMillis()) {
        return { response: paymentResponse(existing.id, data, true, 'sending') };
      }
      if (data.email_sent_at && (requestData?.resendEmail !== true
          || now.toMillis() - data.email_sent_at.toMillis() < EMAIL_RESEND_COOLDOWN_MS)) {
        return { response: paymentResponse(existing.id, data, true, 'not_sent') };
      }
      transaction.update(existing.ref, { email_sending_until: emailClaimUntil });
      return { clubRef, member, displayName, paymentRef: existing.ref, season, data, emailClaimUntil, alreadyExists: true };
    }
    // Subsequent category changes have distinct documents and bank references.
    const paymentRef = (replacing || paid.length)
      ? payments.doc(crypto.randomUUID()) : payments.doc(obligationId);
    if (existing?.exists && !paid.length) {
      throw new HttpsError('failed-precondition', 'Votre demande de cotisation doit être vérifiée par le club.');
    }

    const bankSettings = await resolveClubBankSettings(clubRef, transaction);
    const lifrasId = resolveLifrasId(member, uid);
    const { token, reservationRef } = await findAvailableReferenceToken(clubRef, payments, transaction);
    const communication = ['+++COT', startYear, period === 'sept_dec' ? 'SEP' : 'JAN', token].join('-') + '+++';
    const epcPayload = buildEpcQrPayload({ ...bankSettings, amount, communication });
    const qrDataUrl = await require('qrcode').toDataURL(epcPayload, {
      errorCorrectionLevel: 'M', margin: 2, width: 512,
    });
    const data = {
      memberId: uid,
      member_id: uid,
      member_name_snapshot: displayName,
      member_email_snapshot: member.email || '',
      lifras_id_snapshot: String(lifrasId).replace(/^MID/, ''),
      tariff_code: tariffCode,
      apply_membership_category: Boolean(explicitTariff),
      previous_membership_category: member.membership_category_code || null,
      tariff_label_snapshot: tariff.label,
      tariff_id: tariff.id || tariffCode,
      tariff_label: tariff.label,
      seasonId,
      season_id: seasonId,
      season_label: season.label || String(startYear),
      period,
      amount,
      full_tariff_amount: fullAmount,
      previously_paid_amount: paidCents / 100,
      basis_payment_ids: paid.map((payment) => payment.id),
      reference_token: token,
      payment_communication: communication,
      paymentCommunication: communication,
      ogm: communication,
      ogm_display: communication,
      status: 'awaiting_payment',
      validity_from: admin.firestore.Timestamp.fromDate(period === 'sept_dec'
        ? new Date(Date.UTC(startYear - 1, 8, 1, 12)) : new Date(Date.UTC(startYear, 0, 1, 12))),
      validity_until: validityUntil,
      ...bankSettings,
      epcPayload,
      qrDataUrl,
      email_sending_until: emailClaimUntil,
      created_at: now,
      updated_at: now,
    };
    if (replacing) {
      transaction.update(oldPayment.ref, { status: 'superseded', superseded_by: paymentRef.id, updated_at: now });
    }
    transaction.create(reservationRef, { payment_id: paymentRef.id });
    transaction.create(paymentRef, data);
    return { clubRef, member, displayName, paymentRef, season, data, emailClaimUntil, alreadyExists: false };
  });
}

function readCaller(request) {
  if (!request.auth?.uid) throw new HttpsError('unauthenticated', 'Authentification requise');
  const clubId = typeof request.data?.clubId === 'string' ? request.data.clubId.trim() : '';
  if (!clubId || clubId.includes('/')) {
    throw new HttpsError('invalid-argument', 'clubId invalide', { code: 'INVALID_INPUT' });
  }
  return { clubId, uid: request.auth.uid };
}

exports.getCotisationPaymentOptions = onCall({ region: REGION }, async (request) => {
  const { clubId, uid } = readCaller(request);
  const db = admin.firestore();
  try {
    const clubRef = getClubRef(db, clubId);
    return await db.runTransaction(async (transaction) => {
      const { member, startYear, period, periodReason, seasonId } = await readPaymentContext(clubRef, uid, transaction);
      const payments = await readSeasonPayments(clubRef.collection('cotisation_payments'), uid, seasonId, transaction);
      const pending = payments.filter((payment) => payment.get('status') === 'awaiting_payment');
      return {
        period,
        periodReason,
        seasonId,
        alreadyCovered: isAlreadyCovered(member, resolveValidityUntil(startYear), payments),
        hasPendingConflict: pendingConflict(pending, period),
        legacyPayments: payments.filter((payment) => !payment.get('memberId') && payment.get('member_id') === uid &&
            ['awaiting_payment', 'paid'].includes(payment.get('status'))).map((payment) => ({
          id: payment.id,
          status: payment.get('status'),
          period: payment.get('period') || 'jan_dec',
          amount: Number.isFinite(payment.get('amount')) ? payment.get('amount') : 0,
          tariffCode: payment.get('tariff_code') || '',
          tariffLabel: payment.get('tariff_label_snapshot') || payment.get('tariff_label') || '',
          communication: payment.get('payment_communication') || payment.get('paymentCommunication') || '',
          iban: payment.get('iban') || null,
          bankTransactionId: payment.get('bank_transaction_id') || null,
          emailSentAt: payment.get('email_sent_at')?.toDate?.().toISOString() || null,
        })),
      };
    }, { readOnly: true });
  } catch (error) {
    throw mapErrorToHttps(error, HttpsError);
  }
});

exports.createCotisationPayment = onCall(
  { region: REGION, memory: '256MiB', timeoutSeconds: 60, maxInstances: 10 },
  async (request) => {
    const { clubId, uid } = readCaller(request);
    try {
      const db = admin.firestore();
      const prepared = await preparePayment(db, clubId, uid, request.data);
      if (prepared.response) {
        if (prepared.response.status === 'already_covered' && !request.data?.seasonId) {
          throw buildDomainError('COTISATION_ALREADY_VALID', 'Votre cotisation couvre déjà cette saison.');
        }
        return prepared.response;
      }
      const { clubRef, member, displayName, paymentRef, season, data, emailClaimUntil, alreadyExists } = prepared;
      const emailSentAt = await sendCotisationPaymentEmail({
        clubRef, clubId, member, displayName, paymentRef, season,
        period: data.period,
        tariff: { label: data.tariff_label_snapshot || data.tariff_label },
        amount: data.amount,
        communication: data.payment_communication,
        bankSettings: { iban: data.iban, beneficiary: data.beneficiary },
        qrDataUrl: data.qrDataUrl,
        authorizeDelivery: () => authorizeEmailHandoff(db, paymentRef, emailClaimUntil),
      });
      if (!emailSentAt) {
        if (!request.data?.seasonId) {
          throw buildDomainError('COTISATION_ALREADY_VALID', 'Votre cotisation couvre déjà cette saison.');
        }
        return { status: 'already_covered', emailDelivery: 'not_sent', period: data.period };
      }
      return paymentResponse(paymentRef.id, { ...data, email_sent_at: emailSentAt }, alreadyExists, 'sent');
    } catch (error) {
      throw mapErrorToHttps(error, HttpsError);
    }
  },
);
