/**
 * Instalment lines of a registration: what each person owes per instalment.
 *
 * This module is the single place that derives those lines from the event
 * (payment plan + tariff) and the registration (tariff, supplements). The
 * registration commands use it when they create a registration; the
 * `ensureInstallmentLines` triggers and the daily payment check use it to add
 * lines that are missing, whatever created or changed the registration.
 *
 * Existing lines are never changed here: an amount that an administrator
 * edited and a line that is paid stay exactly as they are.
 * See CalyCompta/docs/PAYMENT_LEDGER_ARCHITECTURE.md.
 */

function initialInstallmentPayments(operation, tariff, supplementTotal) {
  if (operation.payment_plan_enabled !== true || !Array.isArray(operation.payment_installments)) return {};
  const amounts = tariff && typeof tariff.installment_amounts === 'object'
    ? tariff.installment_amounts : {};
  const result = {};
  let extraApplied = supplementTotal <= 0;
  for (const installment of operation.payment_installments) {
    if (!installment || typeof installment.id !== 'string' || !installment.id) continue;
    let amount = Number(amounts[installment.id] || 0);
    if (!Number.isFinite(amount) || amount < 0) amount = 0;
    if (!extraApplied && amount > 0) {
      amount += supplementTotal;
      extraApplied = true;
    }
    result[installment.id] = { status: amount > 0 ? 'unpaid' : 'waived', amount_due: amount };
  }
  const firstId = operation.payment_installments.find(item => item && result[item.id])?.id;
  if (!extraApplied && firstId) {
    result[firstId] = { status: 'unpaid', amount_due: result[firstId].amount_due + supplementTotal };
  }
  return result;
}

function toCents(value) {
  return Math.round(Number(value || 0) * 100);
}

function isPlanOperation(operation) {
  return operation?.payment_plan_enabled === true
    && Array.isArray(operation.payment_installments)
    && operation.payment_installments.some((item) => item && typeof item.id === 'string' && item.id);
}

function planInstallmentIds(operation) {
  return (operation.payment_installments || [])
    .filter((item) => item && typeof item.id === 'string' && item.id)
    .map((item) => item.id);
}

function isActiveRegistration(inscription) {
  const status = inscription?.registration_status || 'confirmed';
  return status !== 'canceled' && status !== 'waitlisted';
}

function isSettledRegistration(inscription) {
  return inscription?.paye === true
    || ['paid', 'waived'].includes(String(inscription?.payment_status || '').toLowerCase());
}

function tariffOf(operation, inscription) {
  return (operation.event_tariffs || []).find((tariff) => tariff && tariff.id === inscription.tariff_id) || null;
}

function hasInstallmentAmounts(operation, tariff) {
  const amounts = tariff && typeof tariff.installment_amounts === 'object' ? tariff.installment_amounts : null;
  return Boolean(amounts) && planInstallmentIds(operation).some((id) => Number(amounts[id]) > 0);
}

/**
 * What must be written so that a registration has a line for every instalment
 * of the plan. Returns `{ lines, added }` with the complete map to store, or
 * `{ lines: null, reason }` when nothing can or needs to be written.
 */
function planMissingInstallmentLines(operation, inscription) {
  if (!isPlanOperation(operation)) return { lines: null, reason: 'no_plan' };
  if (!inscription || !isActiveRegistration(inscription)) return { lines: null, reason: 'inactive' };
  const existing = inscription.installment_payments && typeof inscription.installment_payments === 'object'
    ? inscription.installment_payments : {};
  const missing = planInstallmentIds(operation).filter((id) => !existing[id]);
  if (missing.length === 0) return { lines: null, reason: 'complete' };
  const hasLines = Object.keys(existing).length > 0;
  // A registration that was settled as one payment must not be given open
  // instalments afterwards; a person decides what it still owes.
  if (!hasLines && isSettledRegistration(inscription)) return { lines: null, reason: 'settled_without_lines' };
  const tariff = tariffOf(operation, inscription);
  if (!hasInstallmentAmounts(operation, tariff)) return { lines: null, reason: 'no_tariff_amounts' };

  // Supplements belong to the first open instalment and are only applied
  // when the whole set is created; existing lines already carry them.
  const expected = initialInstallmentPayments(operation, tariff, hasLines ? 0 : Number(inscription.supplement_total || 0));
  const lines = { ...existing };
  for (const id of missing) lines[id] = expected[id];
  return { lines, added: missing };
}

/**
 * Problems a person has to look at. An empty list means the registration is
 * consistent: a line per instalment and a total equal to the price.
 */
function installmentLineProblems(operation, inscription) {
  if (!isPlanOperation(operation) || !inscription || !isActiveRegistration(inscription)) return [];
  const existing = inscription.installment_payments && typeof inscription.installment_payments === 'object'
    ? inscription.installment_payments : {};
  const ids = planInstallmentIds(operation);
  const problems = [];
  const missing = ids.filter((id) => !existing[id]);
  if (missing.length > 0) {
    problems.push({ code: 'missing_lines', reason: planMissingInstallmentLines(operation, inscription).reason, missing });
  }
  const unknown = Object.keys(existing).filter((id) => !ids.includes(id));
  if (unknown.length > 0) problems.push({ code: 'unknown_lines', unknown });
  if (missing.length === 0) {
    const dueCents = Object.values(existing).reduce((sum, line) => sum + toCents(line?.amount_due), 0);
    const priceCents = toCents(inscription.prix) + toCents(inscription.supplement_total);
    if (dueCents !== priceCents) problems.push({ code: 'total_differs_from_price', due_cents: dueCents, price_cents: priceCents });
  }
  return problems;
}

/** The parts of an event that decide the instalment lines of its registrations. */
function planSignature(operation) {
  if (!operation) return '';
  return JSON.stringify({
    enabled: operation.payment_plan_enabled === true,
    installments: planInstallmentIds(operation),
    tariffs: (operation.event_tariffs || []).map((tariff) => [
      tariff?.id || '',
      Object.entries((tariff && typeof tariff.installment_amounts === 'object' && tariff.installment_amounts) || {}).sort(),
    ]).sort(),
  });
}

module.exports = {
  initialInstallmentPayments,
  installmentLineProblems,
  isActiveRegistration,
  isPlanOperation,
  planInstallmentIds,
  planMissingInstallmentLines,
  planSignature,
};
