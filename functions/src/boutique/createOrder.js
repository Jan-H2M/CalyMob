const { onCall, HttpsError } = require('firebase-functions/v2/https');
const admin = require('firebase-admin');
const { randomUUID } = require('crypto');
const { resolvePersonalizationColor } = require('./personalizationColors');
const { currentBoutiquePayment, assertCurrentPayment } = require('./paymentContext');
const {
  REGION,
  assertBoutiqueAccess,
  evaluateBoutiqueAccess,
  buildDomainError,
  buildEpcQrPayload,
  buildInvalidInputError,
  getClubRef,
  mapErrorToHttps,
  parseMoney,
  parsePositiveInteger,
} = require('./shared');
const {
  buildEmailRouting,
  logEmailHistoryAndCommunication,
  renderCommunicationTemplate,
  resolveCommunicationTemplate,
} = require('../utils/communicationTemplates');
const { sendEmailWithConfig } = require('../utils/emailDelivery');

function resolveVariantUnitPrice(product, variant) {
  if (typeof variant.salePriceOverride === 'number') {
    return variant.salePriceOverride;
  }
  if (product.pricing && typeof product.pricing.salePriceOverride === 'number') {
    return product.pricing.salePriceOverride;
  }
  if (product.pricing && typeof product.pricing.salePrice === 'number') {
    return product.pricing.salePrice;
  }
  return 0;
}

function resolveDeliveryMode(item, product) {
  const candidate = item.deliveryMode || item.delivery_mode || item.selectedDeliveryMode;
  const allowedModes = Array.isArray(product.deliveryModes) && product.deliveryModes.length > 0
    ? product.deliveryModes
    : ['pool_pickup'];
  if (candidate && typeof candidate === 'string' && allowedModes.includes(candidate)) {
    return candidate;
  }
  return Array.isArray(product.deliveryModes) && product.deliveryModes.length > 0
    ? product.deliveryModes[0]
    : 'pool_pickup';
}

function sanitizeDeliveryAddress(deliveryMode, value) {
  if (deliveryMode !== 'post') return null;
  const address = value && typeof value === 'object' ? value : {};
  const line1 = typeof address.line1 === 'string' ? address.line1.trim() : '';
  const postalCode = typeof address.postalCode === 'string' ? address.postalCode.trim() : '';
  const city = typeof address.city === 'string' ? address.city.trim() : '';
  const country = typeof address.country === 'string' ? address.country.trim() : '';

  if (!line1 || !postalCode || !city || !country) {
    throw buildInvalidInputError('INVALID_INPUT', {
      missing: 'deliveryAddress',
    });
  }

  return {
    name: typeof address.name === 'string' ? address.name.trim() : '',
    line1,
    line2: typeof address.line2 === 'string' ? address.line2.trim() : '',
    postalCode,
    city,
    country,
  };
}

function resolveDeliverySurcharge(product, deliveryMode) {
  if (!deliveryMode || !product.deliverySurcharges || typeof product.deliverySurcharges !== 'object') {
    return 0;
  }
  return parseMoney(product.deliverySurcharges[deliveryMode]);
}

function resolveMinimumOrderQuantity(product) {
  const embroidery = product.embroidery && typeof product.embroidery === 'object'
    ? product.embroidery
    : {};
  if (embroidery.enabled !== true) return 1;
  const constraints = embroidery.productionConstraints && typeof embroidery.productionConstraints === 'object'
    ? embroidery.productionConstraints
    : {};
  return parsePositiveInteger(constraints.minimumOrderQuantity) || 1;
}

function cleanString(value) {
  return typeof value === 'string' ? value.trim() : '';
}

function buildBuyerFromMember(member, authUid, memberId = authUid) {
  const source = member && typeof member === 'object' ? member : {};
  const email = cleanString(source.email);
  const displayName = cleanString(source.displayName)
    || cleanString(source.display_name)
    || cleanString(source.name)
    || `${cleanString(source.prenom || source.firstName)} ${cleanString(source.nom || source.lastName)}`.trim();

  if (!email || !displayName) {
    throw buildInvalidInputError('INVALID_INPUT', {
      missing: !email ? 'member.email' : 'member.displayName',
    });
  }

  return {
    userId: authUid,
    displayName,
    email,
    phone: cleanString(source.phoneNumber)
      || cleanString(source.phone)
      || cleanString(source.telephone)
      || cleanString(source.gsm),
    memberId: cleanString(memberId) || authUid,
  };
}

// Fix audit 2026-07-19 (K4): de personalisatie-toeslag wordt server-side
// herrekend uit product.embroidery (zelfde logica als de Dart-client,
// BoutiquePersonalizationSelection.surcharge). De door de client meegestuurde
// surcharge wordt volledig genegeerd — die was manipuleerbaar en gleed door de
// exacte-bedrag-match heen. Ongeldige zones/waarden → INVALID_INPUT.
function computeCustomizations(product, rawValue) {
  const config = product && typeof product.embroidery === 'object' && product.embroidery !== null
    ? product.embroidery
    : null;
  if (!config || config.enabled !== true) {
    // Product kent geen personalisatie → client-aanvraag defensief negeren.
    return { customizations: null, surcharge: 0 };
  }
  const raw = rawValue && typeof rawValue === 'object' && !Array.isArray(rawValue)
    ? JSON.parse(JSON.stringify(rawValue))
    : {};

  const asNumber = (value) => (Number.isFinite(Number(value)) ? Number(value) : 0);
  const zonesOf = (option) => (option && Array.isArray(option.zones) ? option.zones.map(String) : []);

  const result = {
    technique: config.technique === 'print' ? 'print' : 'embroidery',
    baseType: typeof config.baseType === 'string' ? config.baseType : 'other',
  };
  let surcharge = 0;

  const logoOption = config.clubLogo;
  const rawLogo = raw.clubLogo;
  const logoZones = zonesOf(logoOption);
  // A configured club logo is part of the product, not an optional buyer
  // choice. Canonicalize old/malformed/malicious payloads to the current
  // default zone and always charge the catalogue surcharge.
  if (logoOption && logoOption.enabled === true && logoZones.length > 0) {
    const requestedZone = rawLogo && typeof rawLogo.zone === 'string' ? rawLogo.zone : '';
    const zone = logoZones.includes(requestedZone) ? requestedZone : logoZones[0];
    const logoSurcharge = asNumber(logoOption.surcharge);
    surcharge += logoSurcharge;
    result.clubLogo = { enabled: true, zone, surcharge: logoSurcharge };
  }

  const nameOption = config.name;
  const rawName = raw.name;
  const nameText = rawName && typeof rawName.text === 'string' ? rawName.text.trim() : '';
  if (nameText && nameOption && nameOption.enabled === true) {
    const zone = typeof rawName.zone === 'string' ? rawName.zone : '';
    if (!zonesOf(nameOption).includes(zone)) {
      throw buildInvalidInputError('INVALID_INPUT', { customization: 'name.zone', zone });
    }
    const maxLengthRaw = Number(nameOption.maxLength);
    const maxLength = Number.isInteger(maxLengthRaw) && maxLengthRaw > 0 ? maxLengthRaw : null;
    if (maxLength && nameText.length > maxLength) {
      throw buildInvalidInputError('INVALID_INPUT', {
        customization: 'name.maxLength',
        maxLength,
        length: nameText.length,
      });
    }
    const pricePerCharacter = asNumber(
      nameOption.pricePerCharacter !== undefined ? nameOption.pricePerCharacter : nameOption.surcharge
    );
    const pricingMode = nameOption.pricingMode === 'fixed' ? 'fixed' : 'per_character';
    const fixedPrice = asNumber(nameOption.fixedPrice);
    const nameSurcharge = asNumber(nameOption.surcharge) + (
      pricingMode === 'fixed' ? fixedPrice : nameText.length * pricePerCharacter
    );
    surcharge += nameSurcharge;
    result.name = {
      text: nameText,
      zone,
      pricingMode,
      pricePerCharacter,
      fixedPrice,
      surcharge: nameSurcharge,
    };
    const color = resolvePersonalizationColor(nameOption, rawName.color,
      () => buildInvalidInputError('INVALID_INPUT', { customization: 'name.color' }));
    if (color) result.name.color = color;
  }

  const certOption = config.certification;
  const rawCert = raw.certification;
  const certValue = rawCert && typeof rawCert.value === 'string' ? rawCert.value.trim() : '';
  if (certValue && certOption && certOption.enabled === true) {
    const zone = typeof rawCert.zone === 'string' ? rawCert.zone : '';
    if (!zonesOf(certOption).includes(zone)) {
      throw buildInvalidInputError('INVALID_INPUT', { customization: 'certification.zone', zone });
    }
    const allowedValues = Array.isArray(certOption.allowedValues)
      ? certOption.allowedValues.map(String)
      : [];
    if (allowedValues.length > 0 && !allowedValues.includes(certValue)) {
      throw buildInvalidInputError('INVALID_INPUT', {
        customization: 'certification.value',
        value: certValue,
      });
    }
    const certSurcharge = asNumber(certOption.surcharge);
    surcharge += certSurcharge;
    result.certification = { value: certValue, zone, surcharge: certSurcharge };
    const color = resolvePersonalizationColor(certOption, rawCert.color,
      () => buildInvalidInputError('INVALID_INPUT', { customization: 'certification.color' }));
    if (color) result.certification.color = color;
  }

  if (!result.clubLogo && !result.name && !result.certification) {
    return { customizations: null, surcharge: 0 };
  }

  result.surcharge = surcharge;
  return { customizations: result, surcharge };
}

function extractOrderCounter(orderNumber, year) {
  const match = String(orderNumber || '').match(new RegExp(`^BTQ-${year}-(\\d{4,})$`));
  return match ? Number(match[1]) : 0;
}

// Pure helper exported for contract regression tests. The callable itself is
// still exported through functions/index.js only.
exports.computeCustomizations = computeCustomizations;
exports.buildBuyerFromMember = buildBuyerFromMember;

async function resolveClubBankSettings(clubRef) {
  const [bankSnap, generalSnap, clubInfoSnap] = await Promise.all([
    clubRef.collection('settings').doc('bank').get(),
    clubRef.collection('settings').doc('general').get(),
    clubRef.collection('settings').doc('club_info').get(),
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
    throw buildDomainError('EMAIL_NOT_CONFIGURED', 'La configuration email du club est manquante.');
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

function sanitizeVariantAttributes(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return Object.fromEntries(
    Object.entries(value)
      .map(([key, raw]) => [String(key).trim(), String(raw ?? '').trim()])
      .filter(([key, raw]) => key && raw)
  );
}

function formatBoutiqueOrderItem(item) {
  const snapshot = item.productSnapshot || {};
  const parts = [
    snapshot.name || item.productName || item.product_name || item.name || 'Article',
  ];
  const variantParts = [];
  if (snapshot.variantLabel) variantParts.push(String(snapshot.variantLabel).trim());
  const existingVariantComponents = new Set(
    variantParts.flatMap(part => part.split(/\s*[·|/]\s*/))
      .map(part => part.trim().toLocaleLowerCase('fr'))
      .filter(Boolean)
  );
  for (const value of Object.values(sanitizeVariantAttributes(snapshot.variantAttributes))) {
    const normalizedValue = value.toLocaleLowerCase('fr');
    if (!existingVariantComponents.has(normalizedValue)) {
      variantParts.push(value);
      existingVariantComponents.add(normalizedValue);
    }
  }
  parts.push(...variantParts);

  const customizations = snapshot.customizations || item.customizations || {};
  const customizationParts = [];
  if (customizations.clubLogo?.enabled) {
    customizationParts.push(`logo club${customizations.clubLogo.zone ? ` (${customizations.clubLogo.zone})` : ''}`);
  }
  if (customizations.name?.text) {
    customizationParts.push(`nom « ${customizations.name.text} »${customizations.name.zone ? ` (${customizations.name.zone})` : ''}${customizations.name.color ? ` — couleur : ${customizations.name.color}` : ''}`);
  }
  if (customizations.certification?.value) {
    customizationParts.push(`brevet ${customizations.certification.value}${customizations.certification.zone ? ` (${customizations.certification.zone})` : ''}${customizations.certification.color ? ` — couleur : ${customizations.certification.color}` : ''}`);
  }
  if (customizationParts.length > 0) {
    const technique = customizations.technique === 'print' ? 'Impression' : 'Broderie';
    parts.push(`${technique}: ${customizationParts.join(', ')}`);
  }

  const deliveryLabels = {
    digital: 'Digital',
    pool_pickup: 'Retrait piscine',
    post: 'Envoi postal',
    in_person: 'Remise en main propre',
  };
  if (deliveryLabels[item.deliveryMode]) parts.push(deliveryLabels[item.deliveryMode]);
  return parts.join(' · ');
}

function buildBoutiqueOrderTemplateData(order, emailSettings) {
  const buyer = order.buyer || {};
  const payment = order.payment || {};
  return {
    recipientName: buyer.displayName || buyer.email || '',
    clubName: emailSettings.clubName,
    logoUrl: emailSettings.logoUrl,
    orderNumber: order.orderNumber,
    amount: payment.amount,
    amountFormatted: formatAmount(payment.amount),
    communication: payment.communication || `+++${order.orderNumber}+++`,
    iban: payment.iban || '',
    ibanFormatted: String(payment.iban || '').replace(/\s/g, '').replace(/(.{4})/g, '$1 ').trim(),
    beneficiary: payment.beneficiary || '',
    qrCodeImage: 'cid:qrcode',
    items: Array.isArray(order.items)
      ? order.items.map(item => ({
        name: formatBoutiqueOrderItem(item),
        quantity: item.quantity || item.quantite || item.qty || 1,
      }))
      : [],
  };
}

async function sendBoutiqueOrderEmail({ clubRef, clubId, orderRef, order }, dependencies = {}) {
  const currentPayment = currentBoutiquePayment(order);
  {
    if (!currentPayment.requestId) throw buildDomainError('ORDER_NOT_CANCELLABLE', 'Aucun nouveau virement à demander. Réception bancaire en attente.');
    const QRCode = require('qrcode');
    const qrCodeUrl = await QRCode.toDataURL(currentPayment.epcPayload);
    const fresh = await orderRef.get();
    if (!fresh.exists) throw buildDomainError('ORDER_NOT_FOUND', 'Commande introuvable.');
    assertCurrentPayment(currentPayment, currentBoutiquePayment(fresh.data()));
    order = { ...order, payment: { ...order.payment, amount: currentPayment.amount, communication: currentPayment.communication, qrCodeUrl } };
  }
  const buyer = order.buyer || {};
  const recipientEmail = String(buyer.email || '').trim();
  if (!recipientEmail) {
    throw buildDomainError('EMAIL_MISSING', 'Votre commande ne contient pas d’adresse email.');
  }
  const emailSettings = await resolveClubEmailSettings(clubRef);
  const payment = order.payment || {};
  const templateType = 'boutique_order_payment';
  const templateData = buildBoutiqueOrderTemplateData(order, emailSettings);
  const resolvedTemplate = await resolveCommunicationTemplate(clubRef.firestore, clubId, templateType, 'allow_system_seed');
  const rendered = renderCommunicationTemplate(resolvedTemplate.template, templateData);
  const { escapeExpression } = require('handlebars');
  const subject = currentPayment?.kind === 'supplement' ? `Complément de paiement — ${rendered.subject}` : rendered.subject;
  const notice = order.paymentPlan ? `<p><strong>Demande actuelle : ${formatAmount(currentPayment.amount)} uniquement.</strong> Total de la commande : ${formatAmount(currentPayment.orderTotal)}. Déjà reçu en banque : ${formatAmount(currentPayment.receivedAmount)}. Virement déclaré en cours, non reçu : ${formatAmount(currentPayment.reportedAmount)}.</p><p>Communication libre : <strong>${escapeExpression(currentPayment.communication)}</strong></p><p>${currentPayment.receivedAmount > 0 || currentPayment.reportedAmount > 0 ? 'Ne payez pas à nouveau le total. ' : ''}Les anciens e-mails et QR ne peuvent pas être rappelés. Avant de payer, consultez toujours la demande actuelle dans CalyMob → Mes commandes.</p>` : '';
  // An older/custom template must not omit the manual alternative to its QR.
  const hasDetails = [templateData.amountFormatted, templateData.communication, templateData.beneficiary]
    .every((value) => rendered.html.includes(escapeExpression(value)))
    && [templateData.iban, templateData.ibanFormatted].some((value) => value && rendered.html.includes(escapeExpression(value)))
    && rendered.html.includes('cid:qrcode');
  const fallback = hasDetails ? '' : `<div><h2>Virement bancaire</h2><p>Montant : <strong>${escapeExpression(templateData.amountFormatted)}</strong></p><p>Bénéficiaire : ${escapeExpression(templateData.beneficiary)}</p><p>IBAN : <strong>${escapeExpression(templateData.ibanFormatted)}</strong></p><p>Communication libre (pas une communication structurée) : <strong>${escapeExpression(templateData.communication)}</strong></p>${rendered.html.includes('cid:qrcode') ? '' : '<p>Scannez ce QR avec votre application bancaire :</p><img src="cid:qrcode" alt="QR de paiement" width="280" height="280" />'}</div>`;
  const extra = notice + fallback;
  const html = /<\/body>/i.test(rendered.html)
    ? rendered.html.replace(/<\/body>/i, `${extra}</body>`) : rendered.html + extra;
  const qrBase64 = String(payment.qrCodeUrl || '').replace(/^data:image\/png;base64,/, '');
  const entityLabel = `Commande ${order.orderNumber}`;
  const recipientName = buyer.displayName || recipientEmail;
  const routing = buildEmailRouting(emailSettings.emailConfig, {
    clubId,
    entityType: 'payment',
    entityId: orderRef.id,
    entityLabel,
    recipientEmail,
    recipientName,
  });
  const configuredFromName = emailSettings.provider === 'gmail'
    ? (emailSettings.emailConfig.gmail?.fromName || emailSettings.clubName)
    : (emailSettings.emailConfig.resend?.fromName || emailSettings.clubName);
  // Last read is deliberately after every preparation await, immediately before
  // the external send. A receipt arriving during template/settings resolution
  // must suppress the now-obsolete supplement e-mail.
  if (currentPayment) {
    const latest = await orderRef.get();
    if (!latest.exists) throw buildDomainError('ORDER_NOT_FOUND', 'Commande introuvable.');
    const latestOrder = latest.data();
    assertCurrentPayment(currentPayment, currentBoutiquePayment(latestOrder));
    if (latestOrder.buyer?.userId !== order.buyer?.userId || latestOrder.buyer?.email !== order.buyer?.email) {
      throw buildDomainError('INVALID_INPUT', 'Le destinataire a changé. Rechargez la demande.');
    }
  }
  const result = await (dependencies.sendEmailWithConfig || sendEmailWithConfig)(emailSettings.emailConfig, {
    to: recipientEmail,
    subject,
    html,
    attachments: [
      {
        filename: 'boutique-qrcode.png',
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
    orderRef.update({
      'payment.email_sent_at': now,
      'payment.email_status': 'sent',
      'payment.email_resend_id': result.provider === 'resend' ? result.messageId || null : null,
      'payment.email_gmail_id': result.provider === 'gmail' ? result.messageId || null : null,
      updatedAt: now,
    }),
    logEmailHistoryAndCommunication(clubRef.firestore, clubId, {
      recipientEmail,
      recipientName,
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
      emailType: 'boutique_order_payment',
      templateId: resolvedTemplate.template.id,
      templateName: resolvedTemplate.template.name,
      templateType: 'boutique_order_payment',
      createdAt: now,
      sentAt: now,
      type: 'boutique_order_payment',
      to: recipientEmail,
      subject,
      amount: payment.amount,
      orderId: orderRef.id,
      orderNumber: order.orderNumber,
      entityType: 'payment',
      entityId: orderRef.id,
      entityLabel,
      messageId: result.messageId || null,
      resendId: result.provider === 'resend' ? result.messageId || null : null,
      gmailMessageId: result.provider === 'gmail' ? result.messageId || null : null,
      status: 'sent',
    }, {
      entityType: 'payment',
      entityId: orderRef.id,
      entityLabel,
      templateId: resolvedTemplate.template.id,
      templateName: resolvedTemplate.template.name,
      templateType: 'boutique_order_payment',
      triggerName: 'boutique_order_payment',
      sendType: 'automated',
    }),
  ]);
  return now;
}

async function createBoutiqueOrderHandler(request, dependencies = {}) {
    const db = dependencies.db || admin.firestore();
    const timestampNow = dependencies.timestampNow || (() => admin.firestore.Timestamp.now());
    const timestampFromMillis = dependencies.timestampFromMillis
      || ((value) => admin.firestore.Timestamp.fromMillis(value));
    const serverTimestamp = dependencies.serverTimestamp
      || (() => admin.firestore.FieldValue.serverTimestamp());
    const createUuid = dependencies.randomUUID || randomUUID;
    const accessCheck = dependencies.assertBoutiqueAccess || assertBoutiqueAccess;
    const bankSettingsResolver = dependencies.resolveClubBankSettings || resolveClubBankSettings;
    const orderEmailSender = dependencies.sendBoutiqueOrderEmail || sendBoutiqueOrderEmail;

    if (!request.auth || !request.auth.uid) {
      throw new HttpsError('unauthenticated', 'Authentification requise');
    }

    const clubId = typeof request.data?.clubId === 'string' ? request.data.clubId.trim() : '';
    const items = Array.isArray(request.data?.items) ? request.data.items : [];
    // Older apps always sent deferPaymentEmail=true, including manual transfer.
    // Every new SEPA order now gets its payment mail; never backfill old orders.
    const presentation = request.data?.paymentPresentation ?? 'unspecified';
    if (!['bank', 'email', 'unspecified'].includes(presentation)) {
      throw new HttpsError('invalid-argument', 'Choix de paiement invalide.');
    }

    if (!clubId || items.length === 0) {
      throw new HttpsError('invalid-argument', 'clubId ou items manquant', {
        code: 'INVALID_INPUT',
      });
    }

    const clubRef = getClubRef(db, clubId);
    await accessCheck({ clubRef, authUid: request.auth.uid, HttpsError });

    // Fix audit 2026-07-19 (K5): idempotency-key tegen dubbele orders bij
    // retry, timeout of app-kill tussen server-commit en client-response.
    // De client stuurt een per-checkout gepersisteerde UUID mee; bestaat er al
    // een order met dezelfde key voor deze koper, dan geven we die terug in
    // plaats van een tweede order (met tweede voorraadreservering) te maken.
    const rawIdempotencyKey = typeof request.data?.idempotencyKey === 'string'
      ? request.data.idempotencyKey.trim()
      : '';
    const idempotencyKey = /^[A-Za-z0-9-]{16,64}$/.test(rawIdempotencyKey)
      ? rawIdempotencyKey
      : null;

    const orderRef = clubRef.collection('orders').doc();
    const inventoryMutationsRef = clubRef.collection('inventoryMutations');
    const now = timestampNow();
    const expiresAt = timestampFromMillis(now.toMillis() + (72 * 60 * 60 * 1000));
    const currentYear = new Date(now.toMillis()).getUTCFullYear();
    const orderCounterRef = clubRef.collection('settings').doc(`boutique_order_counter_${currentYear}`);
    const bankSettings = await bankSettingsResolver(clubRef);

    try {
      const result = await db.runTransaction(async (transaction) => {
        const flagsRef = clubRef.collection('settings').doc('feature_flags');
        const memberRef = clubRef.collection('members').doc(request.auth.uid);
        const [flagsSnap, memberSnap] = await Promise.all([
          transaction.get(flagsRef),
          transaction.get(memberRef),
        ]);
        const transactionalAccess = evaluateBoutiqueAccess(
          flagsSnap.exists ? flagsSnap.data() : {},
          memberSnap.exists ? memberSnap.data() : null,
        );
        if (!transactionalAccess.allowed) {
          throw new HttpsError('permission-denied', 'Accès Boutique non autorisé');
        }
        const buyer = buildBuyerFromMember(memberSnap.data(), request.auth.uid, memberSnap.id);

        if (idempotencyKey) {
          const existingSnap = await transaction.get(
            clubRef.collection('orders')
              .where('idempotencyKey', '==', idempotencyKey)
              .where('buyer.userId', '==', request.auth.uid)
              .limit(1),
          );
          if (!existingSnap.empty) {
            const existing = existingSnap.docs[0];
            return {
              duplicate: true,
              orderId: existing.id,
              order: existing.data(),
            };
          }
        }

        const counterSnap = await transaction.get(orderCounterRef);
        const prefix = `BTQ-${currentYear}-`;
        const existingNumbersSnap = await transaction.get(
          clubRef.collection('orders')
            .where('orderNumber', '>=', prefix)
            .where('orderNumber', '<=', `${prefix}\uf8ff`),
        );
        const highestExistingCounter = existingNumbersSnap.docs.reduce((highest, doc) => {
          return Math.max(highest, extractOrderCounter(doc.get('orderNumber'), currentYear));
        }, 0);
        const storedCounter = counterSnap.exists ? Number(counterSnap.get('counter') || 0) : 0;
        const nextCounter = Math.max(storedCounter, highestExistingCounter) + 1;
        const lines = [];
        const productCache = new Map();
        const inventoryReservations = [];
        const physicalStockCache = new Map();
        const physicalReservations = [];
        let itemsSubtotal = 0;
        let deliverySurcharges = 0;

        for (const item of items) {
          const productId = typeof item?.productId === 'string' ? item.productId.trim() : '';
          const variantId = typeof item?.variantId === 'string' ? item.variantId.trim() : '';
          const qty = parsePositiveInteger(item?.qty);

          if (!productId || !variantId || !qty) {
            throw buildInvalidInputError('INVALID_INPUT', { item });
          }

          let cachedProduct = productCache.get(productId);
          if (!cachedProduct) {
            const productRef = clubRef.collection('products').doc(productId);
            const productSnap = await transaction.get(productRef);

            if (!productSnap.exists) {
              throw buildDomainError('PRODUCT_NOT_FOUND', 'Produit introuvable', {
                productId,
                variantId,
              });
            }

            cachedProduct = {
              ref: productRef,
              data: productSnap.data(),
            };
            productCache.set(productId, cachedProduct);
          }

          const product = cachedProduct.data;
          if (product.visibility !== 'published') {
            throw buildDomainError('PRODUCT_NOT_PUBLISHED', 'Produit non publié', {
              productId,
              variantId,
              visibility: product.visibility || null,
            });
          }

          const minimumOrderQuantity = resolveMinimumOrderQuantity(product);
          if (qty < minimumOrderQuantity) {
            throw buildInvalidInputError('INVALID_INPUT', {
              productId,
              variantId,
              minimumOrderQuantity,
              requested: qty,
            });
          }

          const variants = Array.isArray(product.variants) ? product.variants : [];
          const variantIndex = variants.findIndex((entry) => entry && entry.id === variantId);
          if (variantIndex === -1) {
            throw buildDomainError('PRODUCT_NOT_FOUND', 'Variant introuvable', {
              productId,
              variantId,
            });
          }

          const variant = { ...variants[variantIndex] };
          const inventoryMode = product.inventoryMode || 'tracked';
          const allowBackorder = variant.allowBackorder === true;
          const currentStock = Number.isFinite(Number(variant.stockCount)) ? Number(variant.stockCount) : 0;
          let fulfillmentStatus = 'pending';
          let reservedQty = 0;

          if (inventoryMode === 'tracked') {
            if (currentStock >= qty) {
              reservedQty = qty;
              variant.stockCount = currentStock - qty;
              variants[variantIndex] = variant;
              cachedProduct.data = {
                ...product,
                variants,
              };
              productCache.set(productId, cachedProduct);
            } else if (!allowBackorder) {
              throw buildDomainError('OUT_OF_STOCK', 'Stock insuffisant', {
                productId,
                variantId,
                requested: qty,
                available: currentStock,
              });
            } else {
              fulfillmentStatus = 'awaiting_restock';
            }
          } else if (inventoryMode === 'preorder' || allowBackorder) {
            fulfillmentStatus = 'awaiting_restock';
          }

          const { customizations, surcharge: customizationSurcharge } = computeCustomizations(
            product,
            item.customizations || item.personalization
          );
          const deliveryMode = resolveDeliveryMode(item, product);
          const deliveryAddress = sanitizeDeliveryAddress(deliveryMode, item.deliveryAddress);
          const unitPrice = resolveVariantUnitPrice(product, variant) + customizationSurcharge;
          const lineTotal = unitPrice * qty;
          const lineDeliverySurcharge = resolveDeliverySurcharge(product, deliveryMode);

          itemsSubtotal += lineTotal;
          deliverySurcharges += lineDeliverySurcharge;

          const lineId = createUuid();
          let selectedPhysicalUnits = [];
          if (inventoryMode === 'preorder' && deliveryMode !== 'digital' && product.autoReservePhysicalStock === true
              && product.embroidery?.enabled !== true && !customizations) {
            let available = physicalStockCache.get(productId);
            if (!available) {
              const stockSnapshot = await transaction.get(
                clubRef.collection('boutique_physical_stock_units').where('productId', '==', productId),
              );
              available = stockSnapshot.docs.map((snapshot) => ({ ref: snapshot.ref, data: snapshot.data() }));
              physicalStockCache.set(productId, available);
            }
            selectedPhysicalUnits = available.filter(({ ref, data }) => /^[A-Za-z0-9_-]{1,128}$/.test(ref.id)
              && data.variantId === variantId
              && data.destination === 'free' && data.saleStatus === 'sale_ready'
              && data.finish === 'not_required_reviewed' && data.requiresEmbroidery === false
              && typeof data.location === 'string' && data.location.trim()
              && !data.inventoryExcluded && !data.transportMissionId && !data.pickupMissionId
              && !data.handover && !data.customerOrderId && !data.customerLineId).slice(0, qty);
            const selectedIds = new Set(selectedPhysicalUnits.map(({ ref }) => ref.id));
            physicalStockCache.set(productId, available.filter(({ ref }) => !selectedIds.has(ref.id)));
            if (selectedPhysicalUnits.length === qty) fulfillmentStatus = 'pending';
            for (const unit of selectedPhysicalUnits) {
              physicalReservations.push({ ...unit, productId, variantId, lineId });
            }
          }

          lines.push({
            lineId,
            productId,
            variantId,
            qty,
            unitPrice,
            lineTotal,
            supplierId: product.supplierId || '',
            deliveryMode,
            deliveryAddress,
            fulfillmentStatus,
            customizations,
            ...(selectedPhysicalUnits.length ? {
              physicalStockUnitIds: selectedPhysicalUnits.map(({ ref }) => ref.id),
              sourcingChoice: 'embroidered_stock',
              physicalAutoReserved: true,
            } : {}),
            productSnapshot: {
              name: product.name || '',
              variantLabel: variant.label || '',
              variantAttributes: sanitizeVariantAttributes(variant.attributes),
              category: product.category || '',
              inventoryMode,
              allowBackorder,
              reservedQty,
              image: Array.isArray(product.images) ? (product.images[0] || '') : '',
              customizations,
            },
            backorderInfo: fulfillmentStatus === 'awaiting_restock'
              ? { reservedAt: now }
              : null,
          });

          if (reservedQty > 0) {
            inventoryReservations.push({ productId, variantId, qty });
          }
        }

        const orderNumber = `BTQ-${currentYear}-${String(nextCounter).padStart(4, '0')}`;
        const paymentCommunication = `+++${orderNumber}+++`;
        const total = itemsSubtotal + deliverySurcharges;
        const epcPayload = buildEpcQrPayload({
          iban: bankSettings.iban,
          beneficiary: bankSettings.beneficiary,
          amount: total,
          communication: paymentCommunication,
        });
        const qrToDataURL = dependencies.qrToDataURL || require('qrcode').toDataURL;
        const qrCodeUrl = await qrToDataURL(epcPayload);

        for (const unit of physicalReservations) {
          transaction.update(unit.ref, {
            destination: 'customer_reserved',
            customerOrderId: orderRef.id,
            customerLineId: unit.lineId,
            customerName: buyer.displayName,
            updatedAt: now,
            history: [...(unit.data.history || []), {
              kind: 'destination_changed', at: now, by: request.auth.uid,
              from: 'free', to: 'customer_reserved', note: `Commande ${orderNumber}`,
            }],
          });
          transaction.set(inventoryMutationsRef.doc(), {
            productId: unit.productId, variantId: unit.variantId, unitId: unit.ref.id,
            change: -1, reason: 'reservation', orderId: orderRef.id, byUserId: request.auth.uid,
            timestamp: now, createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
          });
        }

        for (const cachedProduct of productCache.values()) {
          transaction.update(cachedProduct.ref, {
            variants: cachedProduct.data.variants,
            updatedAt: serverTimestamp(),
          });
        }

        transaction.set(orderCounterRef, {
          counter: nextCounter,
          year: currentYear,
          updatedAt: serverTimestamp(),
        }, { merge: true });

        const orderData = {
          orderNumber,
          structuredCommunication: paymentCommunication,
          paymentCommunication,
          ogm: null,
          ogm_display: paymentCommunication,
          buyer,
          items: lines,
          pricing: {
            itemsSubtotal,
            deliverySurcharges,
            total,
            currency: 'EUR',
          },
          payment: {
            method: 'qr_transfer',
            presentation,
            email_status: 'pending',
            iban: bankSettings.iban,
            beneficiary: bankSettings.beneficiary,
            amount: total,
            structuredCommunication: paymentCommunication,
            paymentCommunication,
            ogm: null,
            ogm_display: paymentCommunication,
            epcPayload,
            qrCodeUrl,
            status: 'pending',
          },
          status: 'awaiting_payment',
          deliveryPreferences: request.data?.deliveryPreferences || null,
          idempotencyKey: idempotencyKey || null,
          expiresAt,
          migration_source: null,
          _backfill: false,
          createdAt: serverTimestamp(),
          updatedAt: serverTimestamp(),
        };

        transaction.set(orderRef, orderData);

        inventoryReservations.forEach((entry) => {
          const mutationRef = inventoryMutationsRef.doc();
          transaction.set(mutationRef, {
            productId: entry.productId,
            variantId: entry.variantId,
            change: -entry.qty,
            reason: 'reservation',
            orderId: orderRef.id,
            byUserId: request.auth.uid,
            timestamp: now,
            createdAt: serverTimestamp(),
            updatedAt: serverTimestamp(),
          });
        });

        return {
          deliverySurcharges,
          epcPayload,
          itemsSubtotal,
          orderNumber,
          paymentCommunication,
          qrCodeUrl,
          total,
          orderData,
        };
      });

      if (result.duplicate) {
        // Idempotente retry: bestaande order teruggeven, geen nieuwe mail.
        const existingOrder = result.order || {};
        const existingPayment = existingOrder.payment || {};
        console.log(`[createBoutiqueOrder] Idempotent replay voor ${clubId}/${result.orderId} (key match)`);
        return {
          success: true,
          duplicate: true,
          orderId: result.orderId,
          orderNumber: existingOrder.orderNumber || '',
          ogm: null,
          ogm_display: existingOrder.paymentCommunication || '',
          paymentCommunication: existingOrder.paymentCommunication || '',
          total: existingOrder.pricing ? existingOrder.pricing.total : 0,
          expiresAt: existingOrder.expiresAt && existingOrder.expiresAt.toDate
            ? existingOrder.expiresAt.toDate().toISOString()
            : null,
          payment: {
            ogm: null,
            ogm_display: existingOrder.paymentCommunication || '',
            paymentCommunication: existingOrder.paymentCommunication || '',
            iban: existingPayment.iban || bankSettings.iban,
            beneficiary: existingPayment.beneficiary || bankSettings.beneficiary,
            epcPayload: existingPayment.epcPayload || '',
            qrCodeUrl: existingPayment.qrCodeUrl || '',
            presentation: existingPayment.presentation || 'unspecified',
            emailStatus: existingPayment.email_status || null,
          },
        };
      }

      let emailSentAt = null;
      let emailStatus = 'failed';
      {
        try {
          emailSentAt = await orderEmailSender({
            clubRef,
            clubId,
            orderRef,
            order: {
              ...result.orderData,
              pricing: {
                ...result.orderData.pricing,
                total: result.total,
              },
            },
          });
          emailStatus = 'sent';
        } catch (emailError) {
          console.error(`[createBoutiqueOrder] Email failed for ${clubId}/${orderRef.id}:`, emailError);
          await orderRef.update({
            'payment.email_status': 'failed',
            'payment.email_error': emailError.message || 'Email failed',
            updatedAt: serverTimestamp(),
          });
        }
      }

      return {
        success: true,
        orderId: orderRef.id,
        orderNumber: result.orderNumber,
        ogm: null,
        ogm_display: result.paymentCommunication,
        paymentCommunication: result.paymentCommunication,
        total: result.total,
        expiresAt: expiresAt.toDate().toISOString(),
        payment: {
          ogm: null,
          ogm_display: result.paymentCommunication,
          paymentCommunication: result.paymentCommunication,
          iban: bankSettings.iban,
          beneficiary: bankSettings.beneficiary,
          amount: result.total,
          structuredCommunication: result.paymentCommunication,
          presentation,
          epcPayload: result.epcPayload,
          qrCodeUrl: result.qrCodeUrl,
          emailSentAt: emailSentAt?.toDate?.()?.toISOString?.() || null,
          emailStatus,
        },
      };
    } catch (error) {
      console.error(`[createBoutiqueOrder] Failed for ${clubId}/${orderRef.id}:`, error);
      throw mapErrorToHttps(error, HttpsError);
    }
}

exports.createBoutiqueOrderHandler = createBoutiqueOrderHandler;
exports.buildBoutiqueOrderTemplateData = buildBoutiqueOrderTemplateData;
exports.formatBoutiqueOrderItem = formatBoutiqueOrderItem;
exports.sendBoutiqueOrderEmail = sendBoutiqueOrderEmail;
exports.createBoutiqueOrder = onCall(
  {
    region: REGION,
    memory: '512MiB',
    timeoutSeconds: 60,
    maxInstances: 10,
  },
  createBoutiqueOrderHandler,
);

exports.sendBoutiqueOrderPaymentEmail = onCall(
  {
    region: REGION,
    memory: '256MiB',
    timeoutSeconds: 60,
    maxInstances: 10,
  },
  async (request) => {
    if (!request.auth || !request.auth.uid) {
      throw new HttpsError('unauthenticated', 'Authentification requise');
    }

    const db = admin.firestore();
    const clubId = typeof request.data?.clubId === 'string' ? request.data.clubId.trim() : '';
    const orderId = typeof request.data?.orderId === 'string' ? request.data.orderId.trim() : '';
    if (!clubId || !orderId) {
      throw new HttpsError('invalid-argument', 'clubId ou orderId manquant', { code: 'INVALID_INPUT' });
    }

    try {
      const clubRef = getClubRef(db, clubId);
      await assertBoutiqueAccess({ clubRef, authUid: request.auth.uid, HttpsError });

      const orderRef = clubRef.collection('orders').doc(orderId);
      const orderSnap = await orderRef.get();
      if (!orderSnap.exists) {
        throw buildDomainError('ORDER_NOT_FOUND', 'Commande introuvable');
      }
      const order = orderSnap.data();
      if (order.buyer?.userId !== request.auth.uid) {
        throw new HttpsError('permission-denied', 'Accès refusé');
      }
      if (order.paymentPlan) {
        const context = currentBoutiquePayment(order);
        assertCurrentPayment({ requestId: request.data?.requestId, revision: request.data?.revision, amount: request.data?.amount, communication: request.data?.communication }, context);
      }
      if (!order.paymentPlan && (order.status !== 'awaiting_payment' || order.payment?.status !== 'pending')) {
        throw buildDomainError('ORDER_NOT_CANCELLABLE', 'Cette commande n’est plus en attente de paiement.');
      }
      const emailSentAt = await sendBoutiqueOrderEmail({
        clubRef,
        clubId,
        orderRef,
        order,
      });
      return {
        success: true,
        emailSentAt: emailSentAt.toDate().toISOString(),
      };
    } catch (error) {
      throw mapErrorToHttps(error, HttpsError);
    }
  },
);
