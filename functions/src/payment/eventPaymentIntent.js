const crypto = require('crypto');
const admin = require('firebase-admin');
// Canonical payment contract: CalyCompta/docs/PAYMENT_LEDGER_ARCHITECTURE.md

const COLLECTION = 'event_payment_intents';
const SCHEMA_VERSION = 1;

function normalizePaymentCommunication(value) {
  return String(value || '')
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function toCents(value) {
  return Math.round(Number(value || 0) * 100);
}

function buildInstallmentAllocations({
  participantId,
  memberFirstName,
  memberLastName,
  installmentPayment,
}) {
  if (!installmentPayment) return [];

  const allocations = [];
  if (installmentPayment.ownOpen && toCents(installmentPayment.amountDue) > 0) {
    allocations.push({
      inscription_id: participantId,
      person_name: `${memberFirstName || ''} ${memberLastName || ''}`.trim() || 'Membre',
      amount_cents: toCents(installmentPayment.amountDue),
      role: 'member',
    });
  }

  for (const guest of installmentPayment.guests || []) {
    const amountCents = toCents(guest.prix);
    if (!guest.inscriptionId || amountCents <= 0) continue;
    allocations.push({
      inscription_id: guest.inscriptionId,
      person_name: guest.name || 'Invité',
      amount_cents: amountCents,
      role: 'guest',
    });
  }

  return allocations;
}

function buildFlatAllocations({ participantId, memberFirstName, memberLastName, flatAggregation }) {
  if (!flatAggregation) return [];
  const allocations = [];
  if (toCents(flatAggregation.parentAmount) > 0) {
    allocations.push({
      inscription_id: participantId,
      person_name: `${memberFirstName || ''} ${memberLastName || ''}`.trim() || 'Membre',
      amount_cents: toCents(flatAggregation.parentAmount),
      role: 'member',
    });
  }
  for (const guest of flatAggregation.guests || []) {
    if (!guest.inscriptionId || toCents(guest.prix) <= 0) continue;
    allocations.push({
      inscription_id: guest.inscriptionId,
      person_name: guest.name || 'Invité',
      amount_cents: toCents(guest.prix),
      role: 'guest',
    });
  }
  return allocations;
}

// Payment code: four consonants, so it never spells a word and never looks
// like an event number. It sits directly behind the event number, inside the
// +++ wrappers, so it survives banks that cut the communication at 30
// characters ("+++OP-SAAAL-KQTM+++" is 19 characters).
const PAYMENT_CODE_ALPHABET = 'BCDFGHJKLMNPQRSTVWXZ';
const PAYMENT_CODE_LENGTH = 4;
const PAYMENT_CODE_ATTEMPTS = 20;
const VALID_EVENT_NUMBER = /^(?:[PS][A-Z]{4}|\d[A-Z0-9]{5})$/;

function generatePaymentCode(randomInt = crypto.randomInt) {
  let code = '';
  for (let index = 0; index < PAYMENT_CODE_LENGTH; index += 1) {
    code += PAYMENT_CODE_ALPHABET[randomInt(PAYMENT_CODE_ALPHABET.length)];
  }
  return code;
}

function paymentReferenceKey(eventNumber, paymentCode) {
  return `OP-${eventNumber}-${paymentCode}`;
}

function allocationSignature(allocations) {
  return allocations
    .map((allocation) => `${allocation.inscription_id}:${allocation.amount_cents}`)
    .sort()
    .join('|');
}

function buildIntentId(operationId, participantId, installmentId, allocations) {
  const digest = crypto
    .createHash('sha256')
    .update(allocationSignature(allocations))
    .digest('hex')
    .slice(0, 12);
  return `${operationId}__${participantId}__${installmentId}__${digest}`;
}

async function prepareEventPaymentIntent(db, data) {
  const allocations = data.installmentId
    ? buildInstallmentAllocations(data)
    : buildFlatAllocations(data);
  if (allocations.length === 0) return null;

  const expectedAmountCents = allocations.reduce(
    (sum, allocation) => sum + allocation.amount_cents,
    0
  );
  if (expectedAmountCents !== toCents(data.amount)) {
    throw new Error(
      `Payment intent allocation mismatch: allocations=${expectedAmountCents}, QR=${toCents(data.amount)}`
    );
  }

  const intentId = buildIntentId(
    data.operationId,
    data.participantId,
    data.installmentId || 'full',
    allocations
  );
  const ref = db.collection('clubs').doc(data.clubId).collection(COLLECTION).doc(intentId);
  const now = admin.firestore.FieldValue.serverTimestamp();

  const intents = db.collection('clubs').doc(data.clubId).collection(COLLECTION);
  const canIssueCode = VALID_EVENT_NUMBER.test(String(data.eventNumber || ''));
  let paymentCode = null;
  let communication = data.communication;

  await db.runTransaction(async (transaction) => {
    const existing = await transaction.get(ref);
    if (existing.exists && existing.get('status') === 'settled') {
      throw new Error(`Payment intent ${intentId} is already settled`);
    }
    // The same card sent again keeps its code; a new card gets a code that no
    // other payment request of this activity uses.
    paymentCode = (existing.exists && existing.get('payment_code')) || null;
    if (!paymentCode && canIssueCode) {
      for (let attempt = 0; attempt < PAYMENT_CODE_ATTEMPTS && !paymentCode; attempt += 1) {
        const candidate = generatePaymentCode(data.randomInt);
        const taken = await transaction.get(intents
          .where('operation_id', '==', data.operationId)
          .where('payment_code', '==', candidate)
          .limit(1));
        if (taken.empty) paymentCode = candidate;
      }
      if (!paymentCode) throw new Error(`No free payment code for operation ${data.operationId}`);
    }
    communication = paymentCode && typeof data.communicationForCode === 'function'
      ? data.communicationForCode(paymentCode)
      : data.communication;
    transaction.set(ref, {
      schema_version: SCHEMA_VERSION,
      status: 'prepared',
      operation_id: data.operationId,
      event_number: data.eventNumber || null,
      payer_inscription_id: data.participantId,
      installment_id: data.installmentId || null,
      installment_label: data.installmentLabel || null,
      expected_amount_cents: expectedAmountCents,
      allocations,
      allocation_signature: allocationSignature(allocations),
      payment_code: paymentCode,
      payment_reference: paymentCode ? paymentReferenceKey(data.eventNumber, paymentCode) : null,
      communication,
      communication_normalized: normalizePaymentCommunication(communication),
      prepared_at: now,
      updated_at: now,
      ...(existing.exists ? {} : { created_at: now }),
    }, { merge: true });
  });

  return { id: intentId, ref, allocations, expectedAmountCents, paymentCode, communication };
}

async function markEventPaymentIntentIssued(intent, messageId) {
  if (!intent) return;
  await intent.ref.set({
    status: 'issued',
    email_message_id: messageId || null,
    issued_at: admin.firestore.FieldValue.serverTimestamp(),
    updated_at: admin.firestore.FieldValue.serverTimestamp(),
  }, { merge: true });
}

module.exports = {
  COLLECTION,
  SCHEMA_VERSION,
  allocationSignature,
  buildInstallmentAllocations,
  buildFlatAllocations,
  buildIntentId,
  generatePaymentCode,
  markEventPaymentIntentIssued,
  normalizePaymentCommunication,
  PAYMENT_CODE_ALPHABET,
  paymentReferenceKey,
  prepareEventPaymentIntent,
  toCents,
};
