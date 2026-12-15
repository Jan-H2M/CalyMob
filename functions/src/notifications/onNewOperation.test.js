const {
  member, mockFirestore, operation, params, sendNotificationsWithBadge, time,
} = require('./newOperationPush.testSupport');
const { onNewOperation } = require('./onNewOperation');

function create(db, fields = {}) {
  return onNewOperation.handler({ params, time, data: db.snapshot({ ...operation, ...fields }) });
}

afterEach(() => jest.restoreAllMocks());

test.each([
  ['draft', { statut: 'brouillon' }],
  ['missing status', { statut: undefined }],
  ['past date', { date_debut: '2026-12-14T08:59:59.000Z' }],
  ['imported description', { description: 'Importé depuis le calendrier' }],
  ['migration source', { migration_source: 'calendar' }],
  ['backfill flag', { _backfill: true }],
  ['wrong type', { type: 'cotisation' }],
  ['wrong category', { event_category: 'piscine' }],
])('does not send or claim for %s', async (_label, fields) => {
  const db = mockFirestore();
  await create(db, fields);
  expect(db.runTransaction).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});

test.each([
  ['plongee', '🤿 Nouvelle sortie : Zeeland'],
  ['sortie', '📅 Nouvelle sortie : Zeeland'],
])('claims and sends the original %s payload', async (category, title) => {
  const db = mockFirestore();
  const body = 'dimanche 20 décembre 2026 — Scharendijke';
  expect(onNewOperation.options).toEqual({
    document: 'clubs/{clubId}/operations/{operationId}',
    region: 'europe-west1',
  });

  await expect(create(db, { event_category: category })).resolves.toEqual({ success: 1, failure: 0 });

  expect(db.transaction.get).toHaveBeenCalledWith(db.ref);
  expect(db.transaction.update).toHaveBeenCalledTimes(1);
  expect(db.transaction.update).toHaveBeenCalledWith(db.ref, { new_event_push_sent_at: 'server-timestamp' });
  expect(db.transaction.update.mock.invocationCallOrder[0])
    .toBeLessThan(sendNotificationsWithBadge.mock.invocationCallOrder[0]);
  expect(sendNotificationsWithBadge).toHaveBeenCalledTimes(1);
  expect(sendNotificationsWithBadge).toHaveBeenCalledWith('calypso', new Map([['m1', ['m1-token']]]), {
    notification: { title, body },
    data: {
      type: 'new_operation',
      club_id: 'calypso',
      operation_id: 'op1',
      click_action: 'FLUTTER_NOTIFICATION_CLICK',
    },
    android: {
      priority: 'high',
      notification: { channelId: 'event_messages', priority: 'high', sound: 'default' },
    },
    apns: {
      headers: { 'apns-priority': '10', 'apns-expiration': '0' },
      payload: { aps: { alert: { title, body }, sound: 'default', 'content-available': 1 } },
    },
  }, 'new_events');
});

test('does not send when the stored document already has a marker', async () => {
  const db = mockFirestore({ current: { new_event_push_sent_at: null } });
  await create(db);
  expect(db.transaction.get).toHaveBeenCalledWith(db.ref);
  expect(db.transaction.update).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});

test('excludes the creator and members who disabled new-event notifications', async () => {
  const db = mockFirestore({
    members: [member('creator'), member('m1'), member('muted', {
      notification_preferences: { new_events: false },
    })],
  });
  await create(db, { created_by: 'creator' });
  expect(db.where).toHaveBeenCalledWith('app_installed', '==', true);
  expect(sendNotificationsWithBadge).toHaveBeenCalledWith(
    'calypso', new Map([['m1', ['m1-token']]]), expect.any(Object), 'new_events',
  );
});

test('does not claim when there are no eligible recipients', async () => {
  const db = mockFirestore({ members: [member('creator')] });
  await create(db, { created_by: 'creator' });
  expect(db.runTransaction).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});
