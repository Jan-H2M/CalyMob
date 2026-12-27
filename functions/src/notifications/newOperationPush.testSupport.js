jest.mock('firebase-functions/v2/firestore', () => ({
  onDocumentCreated: (options, handler) => ({ options, handler }),
  onDocumentUpdated: (options, handler) => ({ options, handler }),
}));
jest.mock('firebase-admin', () => ({ firestore: jest.fn() }));
jest.mock('firebase-admin/firestore', () => ({
  FieldValue: {
    serverTimestamp: () => 'server-timestamp',
    delete: () => 'delete-field',
  },
}));
jest.mock('../utils/badge-helper', () => ({
  ...jest.requireActual('../utils/badge-helper'),
  sendNotificationsWithBadge: jest.fn(),
}));

const admin = require('firebase-admin');
const { sendNotificationsWithBadge } = require('../utils/badge-helper');

const params = { clubId: 'calypso', operationId: 'op1' };
const time = '2026-12-14T09:00:00.000Z';
const operation = {
  type: 'evenement',
  event_category: 'plongee',
  titre: 'Zeeland',
  lieu: 'Scharendijke',
  statut: 'ouvert',
  date_debut: { toDate: () => new Date('2026-12-20T12:00:00.000Z') },
};

function member(id, fields = {}) {
  return { id, exists: true, data: () => ({ fcm_token: id + '-token', ...fields }) };
}

function mockFirestore({ current = {}, members = [member('m1')] } = {}) {
  jest.resetAllMocks();
  jest.spyOn(console, 'log').mockImplementation(() => {});
  jest.spyOn(console, 'error').mockImplementation(() => {});

  const ref = {
    update: jest.fn(async () => { delete current.new_event_push_sent_at; }),
  };
  const transaction = {
    get: jest.fn(async () => ({ exists: true, data: () => current })),
    update: jest.fn((_ref, fields) => Object.assign(current, fields)),
  };
  const runTransaction = jest.fn(async callback => callback(transaction));
  const where = jest.fn().mockReturnValue({
    get: jest.fn().mockResolvedValue({ empty: members.length === 0, docs: members }),
  });
  const doc = jest.fn().mockReturnValue({ collection: jest.fn().mockReturnValue({ where }) });
  admin.firestore.mockReturnValue({ collection: jest.fn().mockReturnValue({ doc }), runTransaction });
  sendNotificationsWithBadge.mockResolvedValue({ successCount: 1, failureCount: 0 });

  return {
    runTransaction,
    transaction,
    ref,
    where,
    snapshot: data => ({ ref, data: () => data }),
  };
}

module.exports = { member, mockFirestore, operation, params, sendNotificationsWithBadge, time };
