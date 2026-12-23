const { onCall, HttpsError } = require('firebase-functions/v2/https');
const admin = require('firebase-admin');
const { prepareEventPaymentIntent } = require('./eventPaymentIntent');
const {
  aggregatePaymentForInscription,
  ensureEventNumber,
  generatePaymentCommunication,
  resolveInstallmentPaymentForInscription,
} = require('./sendPaymentQrEmail');

function isAdmin(member) {
  return ['admin', 'superadmin'].includes(member?.app_role);
}

function isOrganizer(member) {
  const roles = Array.isArray(member?.clubStatuten) ? member.clubStatuten : [];
  return roles.some((role) => ['O', 'organisateur', 'Organisateur'].includes(role));
}

/**
 * Prepares the payment request behind a QR that is shown on a screen: the
 * same amounts, payment code and immutable allocation snapshot as the QR that
 * is sent by email. Without it an on-screen QR has no payment request, and its
 * bank transfer can only be matched by guessing. Nothing is sent and no
 * payment state changes. See docs/PAYMENT_LEDGER_ARCHITECTURE.md.
 */
async function prepareEventPaymentRequest(db, { clubId, operationId, participantId, installmentId, installmentLabel }) {
  const operationRef = db.collection('clubs').doc(clubId).collection('operations').doc(operationId);
  const [operationSnap, inscriptionSnap] = await Promise.all([
    operationRef.get(),
    operationRef.collection('inscriptions').doc(participantId).get(),
  ]);
  if (!operationSnap.exists || !inscriptionSnap.exists) {
    throw new HttpsError('not-found', 'Activité ou inscription introuvable');
  }
  const operation = operationSnap.data();
  const inscription = inscriptionSnap.data();
  if (inscription.registration_status === 'canceled') {
    throw new HttpsError('failed-precondition', 'Cette inscription est annulée.');
  }

  const installmentPayment = installmentId
    ? await resolveInstallmentPaymentForInscription(db, clubId, operationId, participantId, installmentId)
    : null;
  const aggregation = installmentId
    ? null
    : await aggregatePaymentForInscription(db, clubId, operationId, participantId);
  const amount = installmentPayment ? installmentPayment.aggregatedDue : aggregation?.totalAmount;
  if (typeof amount !== 'number' || amount <= 0) {
    throw new HttpsError('failed-precondition', 'Aucun montant à payer pour cette inscription.');
  }

  const eventNumber = await ensureEventNumber(db, clubId, operationId);
  const memberFirstName = inscription.membre_prenom || '';
  const memberLastName = inscription.membre_nom || '';
  const communicationFor = (paymentCode = '') => generatePaymentCommunication(
    eventNumber,
    operationId,
    operation.titre || operation.title || '',
    null,
    memberFirstName,
    memberLastName,
    installmentLabel || '',
    paymentCode
  );
  const intent = await prepareEventPaymentIntent(db, {
    clubId,
    operationId,
    participantId,
    memberFirstName,
    memberLastName,
    installmentId: installmentId || null,
    installmentLabel: installmentLabel || null,
    installmentPayment,
    flatAggregation: aggregation,
    amount,
    eventNumber,
    communication: communicationFor(),
    communicationForCode: communicationFor,
  });

  return {
    success: true,
    amount,
    communication: intent?.communication || communicationFor(),
    paymentCode: intent?.paymentCode || null,
    paymentIntentId: intent?.id || null,
  };
}

const prepareEventPaymentQr = onCall(
  { region: 'europe-west1', memory: '256MiB', timeoutSeconds: 30, maxInstances: 10 },
  async (request) => {
    if (!request.auth?.uid) throw new HttpsError('unauthenticated', 'Authentification requise');
    const { clubId, operationId, participantId, installmentId, installmentLabel } = request.data || {};
    if (!clubId || !operationId || !participantId) {
      throw new HttpsError('invalid-argument', 'Paramètres de paiement invalides');
    }
    const db = admin.firestore();
    const clubRef = db.collection('clubs').doc(clubId);
    const [callerSnap, inscriptionSnap] = await Promise.all([
      clubRef.collection('members').doc(request.auth.uid).get(),
      clubRef.collection('operations').doc(operationId).collection('inscriptions').doc(participantId).get(),
    ]);
    const caller = callerSnap.exists ? callerSnap.data() : null;
    const isOwner = inscriptionSnap.exists && inscriptionSnap.get('membre_id') === request.auth.uid;
    if (!caller || (!isAdmin(caller) && !isOrganizer(caller) && !isOwner)) {
      throw new HttpsError('permission-denied', 'Vous ne pouvez pas préparer ce paiement');
    }
    try {
      return await prepareEventPaymentRequest(db, { clubId, operationId, participantId, installmentId, installmentLabel });
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      console.error('[prepareEventPaymentQr] failed', error);
      throw new HttpsError('internal', 'Impossible de préparer le paiement');
    }
  },
);

module.exports = { prepareEventPaymentQr, prepareEventPaymentRequest };
