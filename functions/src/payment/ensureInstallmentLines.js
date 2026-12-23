/**
 * Keeps the instalment lines of registrations complete.
 *
 * - onInscriptionInstallmentLines: any created or changed registration of an
 *   event with a payment plan gets the lines it misses. This covers every
 *   writer: the registration commands, older app versions that add a guest
 *   while editing, CalyCompta, scripts.
 * - onEventPaymentPlanWritten: when a payment plan is added to an event, or
 *   its instalments or tariff amounts change, all its registrations get the
 *   lines they miss.
 *
 * Neither trigger sends anything to members and neither changes a line that
 * already exists. Rules in installmentLines.js.
 */
const { onDocumentWritten } = require('firebase-functions/v2/firestore');
const admin = require('firebase-admin');
const {
  isPlanOperation,
  planMissingInstallmentLines,
  planSignature,
} = require('../inscription/installmentLines');

const REGION = 'europe-west1';

/** Adds the missing lines of one registration inside a transaction. */
async function ensureInstallmentLinesForInscription(db, operationRef, inscriptionRef, source) {
  return db.runTransaction(async (transaction) => {
    const [operationSnap, inscriptionSnap] = await Promise.all([
      transaction.get(operationRef),
      transaction.get(inscriptionRef),
    ]);
    if (!operationSnap.exists || !inscriptionSnap.exists) return { added: [], reason: 'missing_document' };
    const plan = planMissingInstallmentLines(operationSnap.data(), inscriptionSnap.data());
    if (!plan.lines) return { added: [], reason: plan.reason };
    transaction.update(inscriptionRef, {
      installment_payments: plan.lines,
      installment_lines_completed_at: admin.firestore.FieldValue.serverTimestamp(),
      installment_lines_completed_by: source,
      updated_at: admin.firestore.FieldValue.serverTimestamp(),
    });
    return { added: plan.added, reason: 'completed' };
  });
}

/** Adds the missing lines of every registration of one event. */
async function ensureInstallmentLinesForOperation(db, operationRef, source) {
  const inscriptions = await operationRef.collection('inscriptions').get();
  const completed = [];
  const skipped = [];
  for (const doc of inscriptions.docs) {
    const result = await ensureInstallmentLinesForInscription(db, operationRef, doc.ref, source);
    if (result.added.length > 0) completed.push({ inscriptionId: doc.id, added: result.added });
    else if (!['complete', 'inactive', 'no_plan'].includes(result.reason)) {
      skipped.push({ inscriptionId: doc.id, reason: result.reason });
    }
  }
  return { completed, skipped };
}

const onInscriptionInstallmentLines = onDocumentWritten(
  { document: 'clubs/{clubId}/operations/{operationId}/inscriptions/{inscriptionId}', region: REGION },
  async (event) => {
    const after = event.data?.after;
    if (!after?.exists) return;
    const { clubId, operationId, inscriptionId } = event.params;
    try {
      const operationRef = after.ref.parent.parent;
      const operationSnap = await operationRef.get();
      if (!operationSnap.exists || !isPlanOperation(operationSnap.data())) return;
      // Cheap check on the event payload; the transaction decides for real.
      if (!planMissingInstallmentLines(operationSnap.data(), after.data()).lines) return;
      const result = await ensureInstallmentLinesForInscription(
        admin.firestore(), operationRef, after.ref, 'onInscriptionInstallmentLines');
      console.log(`[installmentLines] ${clubId}/${operationId}/${inscriptionId}: ${result.reason} ${result.added.join(',')}`);
    } catch (error) {
      // Never rethrow: a retry loop on a registration write helps nobody, and
      // the daily payment check reports what is still missing.
      console.error(`[installmentLines] ${clubId}/${operationId}/${inscriptionId} failed`, error);
    }
  },
);

const onEventPaymentPlanWritten = onDocumentWritten(
  { document: 'clubs/{clubId}/operations/{operationId}', region: REGION },
  async (event) => {
    const after = event.data?.after;
    if (!after?.exists || !isPlanOperation(after.data())) return;
    const before = event.data.before?.exists ? event.data.before.data() : null;
    if (before && planSignature(before) === planSignature(after.data())) return;
    const { clubId, operationId } = event.params;
    try {
      const result = await ensureInstallmentLinesForOperation(
        admin.firestore(), after.ref, 'onEventPaymentPlanWritten');
      console.log(`[installmentLines] ${clubId}/${operationId}: plan changed, completed ${result.completed.length}, skipped ${result.skipped.length}`);
    } catch (error) {
      console.error(`[installmentLines] ${clubId}/${operationId} plan sweep failed`, error);
    }
  },
);

module.exports = {
  ensureInstallmentLinesForInscription,
  ensureInstallmentLinesForOperation,
  onEventPaymentPlanWritten,
  onInscriptionInstallmentLines,
};
