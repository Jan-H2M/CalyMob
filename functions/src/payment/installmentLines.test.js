const {
  installmentLineProblems,
  planMissingInstallmentLines,
  planSignature,
} = require('../inscription/installmentLines');
const {
  buildPaymentIntegrityReport, buildReportHtml, newReportKeys, reportSignature, reviewReason, shouldSendReport,
} = require('./paymentIntegrityCheck');

const operation = {
  payment_plan_enabled: true,
  payment_installments: [
    { id: 'a1', label: 'Acompte 1' }, { id: 'a2', label: 'Acompte 2' }, { id: 'a3', label: 'Solde' },
  ],
  event_tariffs: [
    { id: 'member', price: 810, installment_amounts: { a1: 100, a2: 400, a3: 310 } },
    { id: 'non_diver', price: 280, installment_amounts: { a1: 100, a2: 180, a3: 0 } },
    { id: 'no_plan', price: 50 },
  ],
};

describe('planMissingInstallmentLines', () => {
  test('a registration without lines gets the full set of its tariff, supplements on the first instalment', () => {
    const plan = planMissingInstallmentLines(operation, { tariff_id: 'non_diver', prix: 280, supplement_total: 5 });
    expect(plan.added).toEqual(['a1', 'a2', 'a3']);
    expect(plan.lines).toEqual({
      a1: { status: 'unpaid', amount_due: 105 },
      a2: { status: 'unpaid', amount_due: 180 },
      a3: { status: 'waived', amount_due: 0 },
    });
  });

  test('existing lines are never changed, only missing ones are added', () => {
    const existing = {
      a1: { status: 'paid', amount_due: 100, amount_paid: 100, transaction_id: 'tx' },
      a2: { status: 'unpaid', amount_due: 250 },
    };
    const plan = planMissingInstallmentLines(operation, { tariff_id: 'member', supplement_total: 20, installment_payments: existing });
    expect(plan.added).toEqual(['a3']);
    expect(plan.lines.a1).toBe(existing.a1);
    expect(plan.lines.a2).toBe(existing.a2);
    expect(plan.lines.a3).toEqual({ status: 'unpaid', amount_due: 310 });
  });

  test('nothing is written when lines are complete, the event has no plan or the registration is inactive', () => {
    const complete = { a1: { amount_due: 1 }, a2: { amount_due: 1 }, a3: { amount_due: 1 } };
    expect(planMissingInstallmentLines(operation, { tariff_id: 'member', installment_payments: complete }).reason).toBe('complete');
    expect(planMissingInstallmentLines({ ...operation, payment_plan_enabled: false }, { tariff_id: 'member' }).reason).toBe('no_plan');
    expect(planMissingInstallmentLines(operation, { tariff_id: 'member', registration_status: 'canceled' }).reason).toBe('inactive');
    expect(planMissingInstallmentLines(operation, { tariff_id: 'member', registration_status: 'waitlisted' }).reason).toBe('inactive');
  });

  test('lines that cannot be derived are left for a person', () => {
    expect(planMissingInstallmentLines(operation, { tariff_id: 'unknown' })).toEqual({ lines: null, reason: 'no_tariff_amounts' });
    expect(planMissingInstallmentLines(operation, { tariff_id: 'no_plan' })).toEqual({ lines: null, reason: 'no_tariff_amounts' });
    expect(planMissingInstallmentLines(operation, { tariff_id: 'member', paye: true })).toEqual({ lines: null, reason: 'settled_without_lines' });
  });
});

describe('installmentLineProblems', () => {
  test('a consistent registration has no problems', () => {
    expect(installmentLineProblems(operation, {
      tariff_id: 'member', prix: 810, supplement_total: 0,
      installment_payments: { a1: { amount_due: 100 }, a2: { amount_due: 400 }, a3: { amount_due: 310 } },
    })).toEqual([]);
    expect(installmentLineProblems(operation, { tariff_id: 'member', registration_status: 'canceled' })).toEqual([]);
  });

  test('reports missing lines, unknown lines and a total that differs from the price', () => {
    expect(installmentLineProblems(operation, { tariff_id: 'no_plan', prix: 50 }))
      .toEqual([{ code: 'missing_lines', reason: 'no_tariff_amounts', missing: ['a1', 'a2', 'a3'] }]);
    const problems = installmentLineProblems(operation, {
      tariff_id: 'member', prix: 810,
      installment_payments: { a1: { amount_due: 100 }, a2: { amount_due: 400 }, a3: { amount_due: 300 }, old: { amount_due: 0 } },
    });
    expect(problems).toEqual([
      { code: 'unknown_lines', unknown: ['old'] },
      { code: 'total_differs_from_price', due_cents: 80000, price_cents: 81000 },
    ]);
  });
});

test('the plan signature only changes when instalments or tariff amounts change', () => {
  const same = { ...operation, titre: 'Other title', statut: 'ferme' };
  expect(planSignature(same)).toBe(planSignature(operation));
  expect(planSignature({ ...operation, payment_installments: operation.payment_installments.slice(0, 2) }))
    .not.toBe(planSignature(operation));
  const changed = JSON.parse(JSON.stringify(operation));
  changed.event_tariffs[0].installment_amounts.a1 = 150;
  expect(planSignature(changed)).not.toBe(planSignature(operation));
});

describe('daily payment check', () => {
  const day = (iso) => new Date(`${iso}T10:00:00Z`);
  const receipts = [
    { id: 'r1', montant: 6, allocation_status: 'manual_review', reconcilie: false, date_execution: day('2026-09-07'), contrepartie_nom: 'A', communication: '+++OP-PAAAB+++ plongée' },
    { id: 'r2', montant: 8, allocation_status: 'failed', reconcilie: false, date_execution: day('2026-10-01') },
    { id: 'r3', montant: 130, ponto_match_terminal: 'unmatched', date_execution: day('2026-12-18'), communication: 'Rentrees bar' },
    { id: 'r4', montant: -25.48, ponto_match_terminal: 'manual_review', allocation_status: 'manual_review', date_execution: day('2026-12-17') },
    { id: 'r5', montant: 400, allocation_status: 'manual_review', payment_review_reason: 'payment_code_amount_mismatch', date_execution: day('2026-12-20') },
    { id: 'r4', montant: -25.48, ponto_match_terminal: 'manual_review', allocation_status: 'manual_review', date_execution: day('2026-12-17') },
    { id: 'done', montant: 100, allocation_status: 'manual_review', ponto_match_terminal: 'manual_review', reconcilie: true },
    { id: 'child', montant: 3, allocation_status: 'manual_review', reconcilie: false, parent_transaction_id: 'p' },
    { id: 'parent', montant: 200, ponto_match_terminal: 'unmatched', is_parent: true },
    { id: 'fine', montant: 5, ponto_match_terminal: 'matched' },
  ];
  const report = buildPaymentIntegrityReport({
    operations: [{
      id: 'op', titre: 'EDM 2027 - Colera', ...operation,
      inscriptions: [
        { id: 'ok', membre_prenom: 'Jan', membre_nom: 'A', tariff_id: 'member', prix: 810,
          installment_payments: { a1: { amount_due: 100 }, a2: { amount_due: 400 }, a3: { amount_due: 310 } } },
        { id: 'bad', membre_prenom: 'Myriam', membre_nom: 'P', tariff_id: 'no_plan', prix: 50 },
      ],
    }],
    receipts,
  });

  test('lists registrations to check and every bank line the matching could not handle, with its reason', () => {
    expect(report.problems).toHaveLength(1);
    expect(report.problems[0]).toMatchObject({ person: 'Myriam P', code: 'missing_lines', operation_title: 'EDM 2027 - Colera' });
    expect(report.review.items.map((item) => [item.id, item.reason])).toEqual([
      ['r5', 'payment_code_amount_mismatch'], ['r3', 'unmatched'], ['r4', 'manual_review'], ['r2', 'failed'], ['r1', 'manual_review'],
    ]);
    expect(report.review).toMatchObject({ count: 5, total_cents: 51852, oldest: '2026-09-07' });
    expect(reviewReason({ reconcilie: true, allocation_status: 'failed' })).toBeNull();
    expect(reviewReason({ ponto_match_terminal: 'blocked' }).code).toBe('blocked');
    expect(reviewReason({ cotisation_review_reason: 'amount_mismatch' })).toMatchObject({ code: 'manual_review', detail: 'amount_mismatch' });
  });

  test('the mail separates new lines from lines that were already reported', () => {
    const previous = { keys: ['t:r1:manual_review', 't:r2:failed', 'i:bad:missing_lines'] };
    expect(newReportKeys(report, previous)).toEqual(['t:r3:unmatched', 't:r4:manual_review', 't:r5:payment_code_amount_mismatch']);
    const html = buildReportHtml(report, previous);
    expect(html).toContain('5 ligne(s) bancaire(s) que le système n’a pas su traiter seul');
    expect(html).toContain('Nouveau depuis le dernier message (3)');
    expect(html).toContain('Toujours en attente (2)');
    expect(html).toContain('transactions?openTransaction=r3');
    expect(html.indexOf('Rentrees bar')).toBeLessThan(html.indexOf('OP-PAAAB'));
  });

  test('mails when a new item appears, on Monday while open, and never when all is clean', () => {
    const tuesday = new Date('2026-12-22T07:20:00Z');
    const monday = new Date('2026-12-28T07:20:00Z');
    const reported = { keys: JSON.parse(reportSignature(report)) };
    expect(shouldSendReport(report, null, tuesday)).toBe(true);
    expect(shouldSendReport(report, reported, tuesday)).toBe(false);
    expect(shouldSendReport(report, { keys: reported.keys.slice(1) }, tuesday)).toBe(true);
    // An item that disappeared (handled) is no reason for a mail.
    expect(shouldSendReport(report, { keys: [...reported.keys, 't:gone:unmatched'] }, tuesday)).toBe(false);
    expect(shouldSendReport(report, reported, monday)).toBe(true);
    const clean = buildPaymentIntegrityReport({ operations: [], receipts: [] });
    expect(shouldSendReport(clean, null, monday)).toBe(false);
    expect(shouldSendReport({ ...clean, completed: [{ person: 'x' }] }, null, tuesday)).toBe(true);
  });
});
