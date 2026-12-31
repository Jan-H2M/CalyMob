const crypto = require('node:crypto');
const { Timestamp } = require('firebase-admin/firestore');

jest.mock('firebase-admin', () => ({ firestore: jest.fn() }));
jest.mock('../utils/emailDelivery', () => ({ sendEmailWithConfig: jest.fn() }));
jest.mock('../utils/communicationTemplates', () => ({
  ...jest.requireActual('../utils/communicationTemplates'),
  logEmailHistoryAndCommunication: jest.fn(),
}));

const admin = require('firebase-admin');
const { sendEmailWithConfig } = require('../utils/emailDelivery');
const { createCotisationPayment, getCotisationPaymentOptions } = require('./createPayment');

const root = 'clubs/club-test';
const seasonId = 'tariff-season';
const memberPath = (uid) => root + '/members/' + uid;
const settingsPath = (key) => root + '/settings/' + key;
const paymentPath = (id) => root + '/cotisation_payments/' + id;

function fixture(options = {}) {
  const member = {
    email: 'member@example.test',
    first_name: 'Same',
    last_name: 'Name',
    lifras_id: '12345',
    membership_category_code: 'membre_1ere',
    date_adhesion: '2026-04-01',
    ...options.member,
  };
  const documents = new Map(Object.entries({
    [memberPath('one')]: member,
    [memberPath('two')]: member,
    [root + '/membership_seasons/' + seasonId]: {
      is_active: true,
      payment_status: 'open',
      start_year: 2027,
      tariffs: [
        { code: 'membre_1ere', label: 'Diver', price_jan_dec: 208, price_sept_dec: 225 },
        { code: 'membre_2e', label: 'Diver 2', price_jan_dec: 111 },
        { code: 'instructeur_oa', label: 'Instructor', price_jan_dec: 171 },
        { code: 'instructeur_2e', label: 'Instructor 2', price_jan_dec: 75 },
        { code: 'nageur', label: 'Swimmer', price_jan_dec: 73 },
      ],
    },
    [settingsPath('bank')]: { iban: 'BE00000000000000', beneficiaryName: 'Fixture' },
    [settingsPath('email_config')]: { resend: { apiKey: 'fixture-only', fromEmail: 'fixture@example.test' } },
    ...options.documents,
  }));

  const snapshot = (ref) => {
    const data = documents.get(ref.path);
    return { ref, id: ref.id, exists: data != null, data: () => data, get: (field) => data?.[field] };
  };
  const db = {
    collection: (path) => collection(path),
    runTransaction: jest.fn((work) => {
      // Serialize commits so both calls race for the same committed claim
      // while the first caller is still in the external mail provider.
      const committed = lastTransaction.then(async () => {
        options.beforeTransaction?.(documents);
        const writes = [];
        const result = await work({
          get: (ref) => ref.get(),
          create: (ref, data) => {
            if (documents.has(ref.path)) throw new Error('Already exists');
            writes.push(() => documents.set(ref.path, data));
          },
          update: (ref, data) => writes.push(() => ref.update(data)),
        });
        await Promise.all(writes.map((write) => write()));
        return result;
      });
      lastTransaction = committed.catch(() => {});
      return committed;
    }),
  };
  let lastTransaction = Promise.resolve();
  function collection(path, conditions = [], max = Infinity) {
    return {
      doc: (id) => document(path + '/' + id),
      where: (field, operator, value) => {
        expect(operator).toBe('==');
        return collection(path, [...conditions, [field, value]], max);
      },
      limit: (size) => collection(path, conditions, size),
      get: async () => {
        const docs = [...documents.keys()]
          .filter((key) => key.startsWith(path + '/') && !key.slice(path.length + 1).includes('/'))
          .filter((key) => conditions.every(([field, value]) => documents.get(key)[field] === value))
          .slice(0, max)
          .map((key) => snapshot(document(key)));
        return { docs, empty: docs.length === 0 };
      },
    };
  }
  function document(path) {
    const ref = {
      id: path.split('/').at(-1),
      path,
      firestore: db,
      collection: (name) => collection(path + '/' + name),
      get: async () => snapshot(ref),
      update: async (data) => documents.set(path, { ...documents.get(path), ...data }),
    };
    return ref;
  }
  admin.firestore.mockReturnValue(db);
  admin.firestore.Timestamp = Timestamp;
  return { documents, getPayments: () => [...documents.keys()].filter((path) => path.startsWith(paymentPath(''))) };
}

function request(data = {}, uid = 'one') {
  return { auth: { uid }, data: { clubId: 'club-test', seasonId, ...data } };
}

beforeEach(() => {
  jest.restoreAllMocks();
  jest.clearAllMocks();
  sendEmailWithConfig.mockResolvedValue({ provider: 'resend', messageId: 'mail-one' });
});

test('coverage through the target day prevents create and resend', async () => {
  const state = fixture({ member: { cotisation_validite: Timestamp.fromDate(new Date('2028-01-30T23:00:00Z')) } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', resendEmail: true })))
    .resolves.toMatchObject({ status: 'already_covered', emailDelivery: 'not_sent' });
  expect(state.getPayments()).toHaveLength(0);
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('a paid legacy payment for either period covers the whole season', async () => {
  const state = fixture({ documents: {
    [paymentPath('old')]: { member_id: 'one', season_id: seasonId, period: 'sept_dec', status: 'paid' },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', resendEmail: true })))
    .resolves.toMatchObject({ status: 'already_covered', emailDelivery: 'not_sent' });
  expect(state.getPayments()).toEqual([paymentPath('old')]);
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ alreadyCovered: true });
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('an older app gets a coverage error instead of a misleading mail success', async () => {
  fixture({ member: { cotisation_validite: '2028-01-31' } });
  await expect(createCotisationPayment.run(request({ seasonId: undefined, period: 'jan_dec' })))
    .rejects.toMatchObject({ details: { code: 'COTISATION_ALREADY_VALID' } });
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('pre-September members cannot choose the extended period', async () => {
  fixture();
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ period: 'jan_dec', seasonId, alreadyCovered: false });
  await expect(createCotisationPayment.run(request({ period: 'sept_dec' })))
    .rejects.toMatchObject({ details: { code: 'COTISATION_PERIOD_NOT_ELIGIBLE' } });
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('September eligibility uses the Brussels join day and honors admin policy', async () => {
  fixture({ member: { date_adhesion: Timestamp.fromDate(new Date('2026-08-31T22:00:00Z')) } });
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ period: 'sept_dec' });
  fixture({
    member: { date_adhesion: '2026-09-10' },
    documents: { [settingsPath('cotisation_policy')]: { septDecStartDate: '2026-10-01' } },
  });
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ period: 'jan_dec' });
});

test('two devices create one obligation and send one email', async () => {
  const state = fixture();
  let arrived;
  const sending = new Promise((resolve) => { arrived = resolve; });
  let finish;
  sendEmailWithConfig.mockImplementationOnce(() => {
    arrived();
    return new Promise((resolve) => { finish = resolve; });
  });
  const first = createCotisationPayment.run(request({ period: 'jan_dec' }));
  await sending;
  const second = await createCotisationPayment.run(request({ period: 'jan_dec', resendEmail: true }));
  expect(second.emailDelivery).toBe('sending');
  finish({ provider: 'resend', messageId: 'mail-one' });
  await expect(first).resolves.toMatchObject({ paymentId: second.paymentId, emailDelivery: 'sent' });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', resendEmail: true })))
    .resolves.toMatchObject({ paymentId: second.paymentId, emailDelivery: 'not_sent' });
  expect(state.getPayments()).toHaveLength(1);
  expect(sendEmailWithConfig).toHaveBeenCalledTimes(1);
});

test('two people with the same names and LIFRAS ID get different references', async () => {
  fixture();
  const first = await createCotisationPayment.run(request({ period: 'jan_dec' }, 'one'));
  const second = await createCotisationPayment.run(request({ period: 'jan_dec' }, 'two'));
  expect(first.paymentCommunication).toMatch(/^\+\+\+COT-2027-JAN-[A-HJKMNP-Z2-9]{10}\+\+\+$/);
  expect(first.paymentCommunication).not.toBe(second.paymentCommunication);
});

test('a reservation and a historical payment token both cause collision retries', async () => {
  const occupied = root + '/cotisation_reference_tokens/' + 'A'.repeat(10);
  const old = paymentPath('previous-payment');
  const state = fixture({ documents: {
    [occupied]: { payment_id: 'another-payment' },
    [old]: { memberId: 'old-user', seasonId: 'old-season', reference_token: 'B'.repeat(10) },
  } });
  const randomInt = jest.spyOn(crypto, 'randomInt');
  for (let index = 0; index < 30; index += 1) {
    randomInt.mockReturnValueOnce(Math.floor(index / 10));
  }

  const result = await createCotisationPayment.run(request({ period: 'jan_dec' }));
  const issued = state.documents.get(paymentPath(result.paymentId));
  expect(issued.reference_token).toBe('C'.repeat(10));
  expect(state.documents.get(occupied).payment_id).toBe('another-payment');
  expect(state.documents.get(root + '/cotisation_reference_tokens/' + issued.reference_token))
    .toEqual({ payment_id: result.paymentId });
});

test('settling between creation and email handoff prevents provider invocation', async () => {
  let transactions = 0;
  const state = fixture({ beforeTransaction(documents) {
    transactions += 1;
    if (transactions !== 2) return;
    const path = [...documents.keys()].find((key) => key.startsWith(paymentPath('')));
    documents.set(path, { ...documents.get(path), status: 'paid' });
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec' })))
    .resolves.toMatchObject({ status: 'already_covered', emailDelivery: 'not_sent' });
  expect(state.getPayments()).toHaveLength(1);
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('explicit standard is respected and explicit extended cannot bypass eligibility', async () => {
  fixture({ member: { date_adhesion: '2026-09-10', membership_period: 'jan_dec' } });
  await expect(getCotisationPaymentOptions.run(request()))
    .resolves.toMatchObject({ period: 'jan_dec', periodReason: 'assigned_standard' });

  fixture({ member: { date_adhesion: '2026-08-31', membership_period: 'sept_dec' } });
  await expect(getCotisationPaymentOptions.run(request()))
    .resolves.toMatchObject({ period: 'jan_dec', periodReason: 'assigned_extended_not_eligible' });
});

test('a legacy pending obligation keeps its existing reference and document ID', async () => {
  fixture({ documents: {
    [paymentPath('old')]: {
      memberId: 'one', seasonId, period: 'jan_dec', status: 'awaiting_payment',
      payment_communication: '+++COT-2026-JAN-AND-ID123+++',
      amount: 208, iban: 'BE00000000000000', beneficiary: 'Fixture',
      qrDataUrl: 'data:image/png;base64,fixture',
    },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec' })))
    .resolves.toMatchObject({ paymentId: 'old', paymentCommunication: '+++COT-2026-JAN-AND-ID123+++' });
});

test('a pending request for a different period stops a second obligation', async () => {
  const state = fixture({ documents: {
    [paymentPath('old')]: { memberId: 'one', seasonId, period: 'sept_dec', status: 'awaiting_payment' },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  expect(state.getPayments()).toEqual([paymentPath('old')]);
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});


test('category change replaces an unpaid request with its own amount and reference', async () => {
  const state = fixture({ member: { membership_category_code: 'membre_2e' } });
  const old = await createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_2e' }));
  const next = await createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_1ere' }));
  expect(next.amount).toBe(208);
  expect(next.paymentCommunication).not.toBe(old.paymentCommunication);
  expect(state.documents.get(paymentPath(old.paymentId))).toMatchObject({ status: 'superseded', superseded_by: next.paymentId });
  expect(state.documents.get(paymentPath(next.paymentId))).toMatchObject({
    status: 'awaiting_payment', tariff_code: 'membre_1ere', apply_membership_category: true,
    previous_membership_category: 'membre_2e', full_tariff_amount: 208, previously_paid_amount: 0,
  });
  expect(sendEmailWithConfig).toHaveBeenCalledTimes(2);
});

test('a confirmed payment is subtracted from the new category in cents', async () => {
  const state = fixture({ member: { membership_category_code: 'membre_2e', cotisation_validite: '2028-01-31' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' },
    [root + '/bank_transactions/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
    [root + '/transactions_bancaires/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
  } });
  const result = await createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_1ere' }));
  expect(result.amount).toBe(97);
  expect(state.documents.get(paymentPath(result.paymentId))).toMatchObject({ amount: 97, previously_paid_amount: 111, full_tariff_amount: 208 });
});

test('only the two membership pairs are allowed, including on the callable', async () => {
  for (const [current, requested, permitted] of [
    ['membre_2e', 'membre_1ere', true], ['instructeur_2e', 'instructeur_oa', true],
    ['membre_2e', 'instructeur_oa', false], ['instructeur_2e', 'membre_1ere', false],
    ['nageur', 'membre_1ere', false], ['membre_1ere', 'nageur', false],
  ]) {
    fixture({ member: { membership_category_code: current } });
    const response = createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: requested }));
    if (permitted) await expect(response).resolves.toMatchObject({ status: 'awaiting_payment' });
    else await expect(response).rejects.toMatchObject({ code: 'permission-denied' });
  }
});

test('unknown already-paid amounts and downgrades go to the club', async () => {
  fixture({ member: { membership_category_code: 'membre_2e', cotisation_validite: '2028-01-31' } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_1ere' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  fixture({ member: { membership_category_code: 'membre_1ere' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 208, tariff_code: 'membre_1ere' },
    [root + '/bank_transactions/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 208, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
    [root + '/transactions_bancaires/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 208, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_2e' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
});


test('partial or duplicate bank settlements never reduce a new charge', async () => {
  const payment = { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' };
  for (const documents of [
    { [paymentPath('paid')]: payment },
    { [paymentPath('paid')]: payment, [paymentPath('duplicate')]: payment },
  ]) {
    fixture({ member: { membership_category_code: 'membre_2e' }, documents });
    await expect(createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_1ere' })))
      .rejects.toMatchObject({ code: 'failed-precondition' });
  }
});


test('returning to the already-paid category cancels a pending supplement', async () => {
  const state = fixture({ member: { membership_category_code: 'membre_2e', cotisation_validite: '2028-01-31' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' },
    [paymentPath('supplement')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'awaiting_payment', amount: 97, tariff_code: 'membre_1ere' },
    [root + '/bank_transactions/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
    [root + '/transactions_bancaires/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_2e', cancelPending: true })))
    .resolves.toMatchObject({ status: 'cancelled_pending' });
  expect(state.documents.get(paymentPath('supplement')).status).toBe('superseded');
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});

test('options project legacy member_id records only to their own member', async () => {
  fixture({ documents: {
    [paymentPath('legacy')]: { member_id: 'one', season_id: seasonId, period: 'jan_dec', status: 'paid', amount: 111, tariff_code: 'membre_2e', bank_transaction_id: 'bank-1' },
  } });
  const result = await getCotisationPaymentOptions.run(request());
  expect(result.legacyPayments).toHaveLength(1);
  expect(result.legacyPayments[0]).toMatchObject({ id: 'legacy', amount: 111, tariffCode: 'membre_2e' });
});

test('a missing or mismatched bank mirror does not authorize a supplement', async () => {
  fixture({ member: { membership_category_code: 'membre_2e' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' },
    [root + '/bank_transactions/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
    [root + '/transactions_bancaires/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 112, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
  } });
  await expect(createCotisationPayment.run(request({ period: 'jan_dec', tariffCode: 'membre_1ere' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
});


test('conflicting member identifiers prevent leaking or reusing another payment', async () => {
  fixture({ documents: {
    [paymentPath('conflict')]: { member_id: 'one', memberId: 'two', seasonId, status: 'awaiting_payment', amount: 999 },
  } });
  await expect(getCotisationPaymentOptions.run(request())).rejects.toMatchObject({ code: 'failed-precondition' });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_1ere' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
});


test('already-paid category also cancels a stale duplicate request for the same category', async () => {
  const state = fixture({ member: { membership_category_code: 'membre_2e' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' },
    [paymentPath('duplicate')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'awaiting_payment', amount: 111, tariff_code: 'membre_2e' },
    [root + '/bank_transactions/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
    [root + '/transactions_bancaires/bank-1']: { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] },
  } });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_2e', cancelPending: true })))
    .resolves.toMatchObject({ status: 'cancelled_pending' });
  expect(state.documents.get(paymentPath('duplicate')).status).toBe('superseded');
});


test('a stale same-category request is never resent at the wrong amount', async () => {
  const state = fixture({ documents: {
    [paymentPath('old')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'awaiting_payment', tariff_code: 'membre_1ere', amount: 171 },
  } });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_1ere', resendEmail: true })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  expect(state.documents.get(paymentPath('old')).status).toBe('awaiting_payment');
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});


test('a stale device or invalid cancellation intent cannot create another charge', async () => {
  const state = fixture({ documents: {
    [paymentPath('pending')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'awaiting_payment', tariff_code: 'membre_1ere', amount: 208 },
  } });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_2e', observedPendingPaymentId: null })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_2e', cancelPending: true })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_1ere', expectedAmountCents: 17100 })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
  expect(state.documents.get(paymentPath('pending')).status).toBe('awaiting_payment');
  expect(sendEmailWithConfig).not.toHaveBeenCalled();
});


test('a previously matched bank receipt that is no longer accepted is not deducted', async () => {
  const row = { cotisation_payment_id: 'paid', devise: 'EUR', montant: 111, matched_entities: [{ entity_type: 'member', entity_id: 'one' }] };
  fixture({ member: { membership_category_code: 'membre_2e' }, documents: {
    [paymentPath('paid')]: { memberId: 'one', seasonId, period: 'jan_dec', status: 'paid', bank_transaction_id: 'bank-1', amount: 111, tariff_code: 'membre_2e' },
    [root + '/bank_transactions/bank-1']: { ...row, statut: 'en_attente' },
    [root + '/transactions_bancaires/bank-1']: { ...row, statut: 'accepte' },
  } });
  await expect(createCotisationPayment.run(request({ tariffCode: 'membre_1ere' })))
    .rejects.toMatchObject({ code: 'failed-precondition' });
});


test.each([
  ['a September beginner', { date_adhesion: '2026-09-10' }, 'sept_dec', 225, '2026-09-01'],
  ['a December beginner', { date_adhesion: '2026-12-31' }, 'sept_dec', 225, '2026-09-01'],
  ['a January beginner', { date_adhesion: '2027-01-05' }, 'jan_dec', 208, '2027-01-01'],
  ['a renewing member', { date_adhesion: '2020-03-01', cotisation_validite: '2027-01-31' }, 'jan_dec', 208, '2027-01-01'],
])('the September tariff charges %s for the right year', async (_who, member, period, amount, from) => {
  const state = fixture({ member });
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ period, alreadyCovered: false });
  const result = await createCotisationPayment.run(request({ period }));
  expect(result.amount).toBe(amount);
  const issued = state.documents.get(paymentPath(result.paymentId));
  expect(issued.validity_from.toDate().toISOString().slice(0, 10)).toBe(from);
  expect(issued.validity_until.toDate().toISOString().slice(0, 10)).toBe('2028-01-31');
});

test('a September beginner is covered for the next year, then renews like everyone else', async () => {
  const member = { date_adhesion: '2026-09-10', membership_period: 'sept_dec', cotisation_validite: '2028-01-31' };
  fixture({ member });
  await expect(getCotisationPaymentOptions.run(request())).resolves.toMatchObject({ alreadyCovered: true });

  fixture({ member, documents: { [root + '/membership_seasons/' + seasonId]: {
    is_active: true, payment_status: 'open', start_year: 2028,
    tariffs: [{ code: 'membre_1ere', label: 'Diver', price_jan_dec: 208, price_sept_dec: 225 }],
  } } });
  await expect(getCotisationPaymentOptions.run(request()))
    .resolves.toMatchObject({ period: 'jan_dec', alreadyCovered: false });
});
