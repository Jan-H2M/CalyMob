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
      start_year: 2026,
      tariffs: [{ code: 'membre_1ere', label: 'Diver', price_jan_dec: 171, price_sept_dec: 225 }],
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
  jest.clearAllMocks();
  sendEmailWithConfig.mockResolvedValue({ provider: 'resend', messageId: 'mail-one' });
});

test('coverage through the target day prevents create and resend', async () => {
  const state = fixture({ member: { cotisation_validite: Timestamp.fromDate(new Date('2027-01-30T23:00:00Z')) } });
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
  fixture({ member: { cotisation_validite: '2027-01-31' } });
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
  expect(first.paymentCommunication).toMatch(/^\+\+\+COT-2026-JAN-[A-F0-9]{64}\+\+\+$/);
  expect(first.paymentCommunication).not.toBe(second.paymentCommunication);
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
