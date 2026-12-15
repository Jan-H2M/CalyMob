const {
  mockFirestore, operation, params, sendNotificationsWithBadge, time,
} = require('./newOperationPush.testSupport');
const { onNewOperation } = require('./onNewOperation');
const { onOperationOpened } = require('./onOperationOpened');

function updateEvent(db, before = {}, after = {}) {
  return {
    params,
    time,
    data: {
      before: db.snapshot({ ...operation, statut: 'brouillon', ...before }),
      after: db.snapshot({ ...operation, ...after }),
    },
  };
}

afterEach(() => jest.restoreAllMocks());

test('claims and sends when a draft opens, using the after snapshot', async () => {
  const db = mockFirestore();
  const event = updateEvent(db, { event_category: 'piscine' }, { titre: 'Nouvelle date' });
  expect(onOperationOpened.options).toEqual(onNewOperation.options);

  await onOperationOpened.handler(event);
  expect(db.transaction.get).toHaveBeenCalledWith(db.ref);
  expect(db.transaction.update).toHaveBeenCalledTimes(1);
  expect(db.transaction.update).toHaveBeenCalledWith(db.ref, { new_event_push_sent_at: 'server-timestamp' });
  expect(sendNotificationsWithBadge).toHaveBeenCalledTimes(1);
  expect(sendNotificationsWithBadge).toHaveBeenCalledWith(
    'calypso', new Map([['m1', ['m1-token']]]),
    expect.objectContaining({ notification: expect.objectContaining({ title: '🤿 Nouvelle sortie : Nouvelle date' }) }),
    'new_events',
  );
});

test.each([
  ['ouvert', 'ferme'],
  ['ferme', 'ouvert'],
  ['annule', 'ouvert'],
  ['brouillon', 'annule'],
  ['ouvert', 'ouvert'],
])('does not claim or send for %s → %s', async (before, after) => {
  const db = mockFirestore();
  await onOperationOpened.handler(updateEvent(db, { statut: before }, { statut: after, lieu: 'Autre lieu' }));
  expect(db.runTransaction).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});

test('ignores a marker-only update', async () => {
  const db = mockFirestore();
  await onOperationOpened.handler(updateEvent(db, { statut: 'ouvert' }, { new_event_push_sent_at: 'server-timestamp' }));
  expect(db.runTransaction).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});

test.each([
  ['past date', { date_debut: '2026-12-14T08:59:59.000Z' }],
  ['import', { description: 'Importé depuis le calendrier' }],
  ['wrong category', { event_category: 'piscine' }],
])('does not claim or send when the opened event has a %s', async (_label, fields) => {
  const db = mockFirestore();
  await onOperationOpened.handler(updateEvent(db, {}, fields));
  expect(db.runTransaction).not.toHaveBeenCalled();
  expect(sendNotificationsWithBadge).not.toHaveBeenCalled();
});

test('shares the marker with the creation trigger', async () => {
  const db = mockFirestore();
  await onNewOperation.handler({ params, time, data: db.snapshot(operation) });
  await onOperationOpened.handler(updateEvent(db));

  expect(db.transaction.get).toHaveBeenCalledTimes(2);
  expect(db.transaction.update).toHaveBeenCalledTimes(1);
  expect(sendNotificationsWithBadge).toHaveBeenCalledTimes(1);
});

test('sends only once when the same opening event is delivered twice', async () => {
  const db = mockFirestore();
  const event = updateEvent(db);
  await onOperationOpened.handler(event);
  await onOperationOpened.handler(event);

  expect(db.transaction.get).toHaveBeenCalledTimes(2);
  expect(db.transaction.update).toHaveBeenCalledTimes(1);
  expect(sendNotificationsWithBadge).toHaveBeenCalledTimes(1);
});

test('clears the marker on a send exception, rethrows it and allows redelivery', async () => {
  const db = mockFirestore();
  const error = new Error('send failed');
  const event = updateEvent(db);
  sendNotificationsWithBadge.mockRejectedValueOnce(error);

  await expect(onOperationOpened.handler(event)).rejects.toBe(error);
  expect(db.ref.update).toHaveBeenCalledWith({ new_event_push_sent_at: 'delete-field' });
  await expect(onOperationOpened.handler(event)).resolves.toEqual({ success: 1, failure: 0 });
  expect(db.transaction.update).toHaveBeenCalledTimes(2);
  expect(sendNotificationsWithBadge).toHaveBeenCalledTimes(2);
});

test('rethrows the original send exception if marker cleanup also fails', async () => {
  const db = mockFirestore();
  const error = new Error('send failed');
  sendNotificationsWithBadge.mockRejectedValueOnce(error);
  db.ref.update.mockRejectedValueOnce(new Error('cleanup failed'));

  await expect(onOperationOpened.handler(updateEvent(db))).rejects.toBe(error);
  expect(db.ref.update).toHaveBeenCalledWith({ new_event_push_sent_at: 'delete-field' });
});
