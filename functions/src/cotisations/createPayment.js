const { createHash } = require('node:crypto');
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

function resolvePrice(tariff, period) {
  return period === 'sept_dec' ? tariff.price_sept_dec : tariff.price_jan_dec;
}

function resolveEligiblePeriod(member, season, policy) {
  const firstSeptember = String(season.start_year) + '-09-01';
  const lastDecember = String(season.start_year) + '-12-31';
  const configured = policy.septDecStartDate;
  const cutoff = typeof configured === 'string' && calendarDate(configured) === configured
    && configured >= firstSeptember && configured <= lastDecember
    ? configured : firstSeptember;
  const joined = calendarDate(member.date_adhesion) || calendarDate(member.date_inscription);
  return policy.septDecEnabled !== false && joined && joined >= cutoff && joined <= lastDecember
    ? 'sept_dec' : 'jan_dec';
}

function resolveValidityUntil(startYear, period) {
  const year = period === 'sept_dec' ? startYear + 2 : startYear + 1;
  return admin.firestore.Timestamp.fromDate(new Date(Date.UTC(year, 0, 31, 12, 0, 0)));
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
  const period = resolveEligiblePeriod(member, season, policy.data() || {});
  return { member, seasonId: seasonDoc.id, season, startYear, period };
}

async function readSeasonPayments(payments, uid, seasonId, transaction) {
  const [current, legacy] = await Promise.all([
    transaction.get(payments.where('memberId', '==', uid)),
    transaction.get(payments.where('member_id', '==', uid)),
  ]);
  return [...new Map([...current.docs, ...legacy.docs]
    .map((payment) => [payment.id, payment])).values()]
    .filter((payment) => (payment.get('seasonId') || payment.get('season_id')) === seasonId);
}

function isAlreadyCovered(member, validityUntil, seasonPayments) {
  const currentValidity = calendarDate(member.cotisation_validite);
  return Boolean(currentValidity && currentValidity >= calendarDate(validityUntil))
    || seasonPayments.some((payment) => payment.get('status') === 'paid');
}

function pendingConflict(pending, period) {
  return pending.length > 1 || (pending.length === 1 && pending[0].get('period') !== period);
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
    const validityUntil = resolveValidityUntil(startYear, period);
    if (isAlreadyCovered(member, validityUntil, seasonPayments)) {
      return { response: { status: 'already_covered', emailDelivery: 'not_sent', period } };
    }

    if (season.payment_status !== 'open') {
      throw buildDomainError('COTISATION_CLOSED',
        season.payment_message || 'Les cotisations ne sont pas ouvertes pour le moment.');
    }
    const token = createHash('sha256')
      .update(JSON.stringify([clubId, uid, seasonId, period])).digest('hex').toUpperCase();
    const pending = seasonPayments.filter((payment) => payment.get('status') === 'awaiting_payment');
    if (pendingConflict(pending, period)) {
      throw new HttpsError('failed-precondition', 'Une demande de cotisation doit être vérifiée par le club.');
    }
    const existing = pending[0] || await transaction.get(payments.doc(token));
    const paymentRef = existing.ref;
    const now = admin.firestore.Timestamp.now();
    const emailClaimUntil = admin.firestore.Timestamp.fromMillis(now.toMillis() + EMAIL_CLAIM_MS);
    const displayName = resolveDisplayName(member);
    if (existing.exists && existing.get('status') === 'awaiting_payment') {
      const data = existing.data();
      if (data.email_sending_until?.toMillis() > now.toMillis()) {
        return { response: paymentResponse(existing.id, data, true, 'sending') };
      }
      if (data.email_sent_at && (requestData?.resendEmail !== true
          || now.toMillis() - data.email_sent_at.toMillis() < EMAIL_RESEND_COOLDOWN_MS)) {
        return { response: paymentResponse(existing.id, data, true, 'not_sent') };
      }
      transaction.update(paymentRef, { email_sending_until: emailClaimUntil });
      return { clubRef, member, displayName, paymentRef, season, data, alreadyExists: true };
    }
    if (existing.exists) {
      throw new HttpsError('failed-precondition', 'Votre demande de cotisation doit être vérifiée par le club.');
    }

    const tariffCode = member.membership_category_code;
    if (!tariffCode) throw buildDomainError('MEMBERSHIP_CATEGORY_MISSING', 'Type de membre manquant');
    const tariffs = Array.isArray(season.tariffs) ? season.tariffs : [];
    const tariff = tariffs.find((entry) => entry?.code === tariffCode);
    if (!tariff) throw buildDomainError('TARIFF_NOT_FOUND', 'Tarif de cotisation introuvable');
    const amount = resolvePrice(tariff, period);
    if (!Number.isFinite(amount) || amount <= 0) {
      throw buildDomainError('TARIFF_UNAVAILABLE', 'Aucun montant disponible pour cette période');
    }

    const bankSettings = await resolveClubBankSettings(clubRef, transaction);
    const lifrasId = resolveLifrasId(member, uid);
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
      tariff_label_snapshot: tariff.label,
      tariff_id: tariff.id || tariffCode,
      tariff_label: tariff.label,
      seasonId,
      season_id: seasonId,
      season_label: season.label || String(startYear),
      period,
      amount,
      payment_communication: communication,
      paymentCommunication: communication,
      ogm: communication,
      ogm_display: communication,
      status: 'awaiting_payment',
      validity_from: admin.firestore.Timestamp.fromDate(new Date(Date.UTC(startYear, period === 'sept_dec' ? 8 : 0, 1, 12))),
      validity_until: validityUntil,
      ...bankSettings,
      epcPayload,
      qrDataUrl,
      email_sending_until: emailClaimUntil,
      created_at: now,
      updated_at: now,
    };
    transaction.create(paymentRef, data);
    return { clubRef, member, displayName, paymentRef, season, data, alreadyExists: false };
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
      const { member, startYear, period, seasonId } = await readPaymentContext(clubRef, uid, transaction);
      const payments = await readSeasonPayments(clubRef.collection('cotisation_payments'), uid, seasonId, transaction);
      const pending = payments.filter((payment) => payment.get('status') === 'awaiting_payment');
      return {
        period,
        seasonId,
        alreadyCovered: isAlreadyCovered(member, resolveValidityUntil(startYear, period), payments),
        hasPendingConflict: pendingConflict(pending, period),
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
      const prepared = await preparePayment(admin.firestore(), clubId, uid, request.data);
      if (prepared.response) {
        if (prepared.response.status === 'already_covered' && !request.data?.seasonId) {
          throw buildDomainError('COTISATION_ALREADY_VALID', 'Votre cotisation couvre déjà cette saison.');
        }
        return prepared.response;
      }
      const { clubRef, member, displayName, paymentRef, season, data, alreadyExists } = prepared;
      // A receipt can settle while the email claim is being acquired.
      const current = await paymentRef.get();
      if (current.get('status') !== 'awaiting_payment') {
        if (!request.data?.seasonId) {
          throw buildDomainError('COTISATION_ALREADY_VALID', 'Votre cotisation couvre déjà cette saison.');
        }
        return { status: 'already_covered', emailDelivery: 'not_sent', period: data.period };
      }
      const emailSentAt = await sendCotisationPaymentEmail({
        clubRef, clubId, member, displayName, paymentRef, season,
        period: data.period,
        tariff: { label: data.tariff_label_snapshot || data.tariff_label },
        amount: data.amount,
        communication: data.payment_communication,
        bankSettings: { iban: data.iban, beneficiary: data.beneficiary },
        qrDataUrl: data.qrDataUrl,
      });
      return paymentResponse(paymentRef.id, { ...data, email_sent_at: emailSentAt }, alreadyExists, 'sent');
    } catch (error) {
      throw mapErrorToHttps(error, HttpsError);
    }
  },
);
