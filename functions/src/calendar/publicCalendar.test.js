const { buildCalendarEvent, googleEventId, publicText, reconcileCalendar, syncOperation } = require('./publicCalendar');

const now = Date.parse('2026-12-31T12:00:00Z');
const dive = (changes = {}) => ({
  type: 'evenement', statut: 'ouvert', titre: 'La Gombe', lieu: 'La Gombe', description: 'Carrière',
  organisateur_nom: 'Jean Dupont', date_debut: '2027-01-10T11:15:00Z', date_fin: '2027-01-10T14:30:00Z', ...changes,
});

function fakeCalendar(initial = []) {
  const store = new Map(initial.map((event) => [event.id, event]));
  const fail = (status) => Object.assign(new Error(`HTTP ${status}`), { response: { status } });
  const events = {
    get: jest.fn(async ({ eventId }) => {
      if (!store.has(eventId)) throw fail(404);
      return { data: store.get(eventId) };
    }),
    insert: jest.fn(async ({ requestBody }) => {
      if (store.has(requestBody.id)) throw fail(409);
      store.set(requestBody.id, requestBody);
    }),
    update: jest.fn(async ({ eventId, requestBody }) => { store.set(eventId, requestBody); }),
    delete: jest.fn(async ({ eventId }) => { store.set(eventId, { id: eventId, status: 'cancelled' }); }),
    list: jest.fn(async () => ({ data: { items: [...store.values()].filter((event) => event.status !== 'cancelled') } })),
  };
  return { events, store };
}

function fakeDb(operations) {
  const docs = () => Object.entries(operations).map(([id, value]) => ({ id, data: () => value }));
  const collection = {
    where: () => ({ get: async () => ({ docs: docs() }) }),
    doc: (id) => ({ get: async () => ({ data: () => operations[id] }) }),
  };
  return { collection: () => ({ doc: () => ({ collection: () => collection }) }) };
}

const sync = (calendar, operation) => syncOperation({
  calendar, calendarId: 'agenda', clubId: 'calypso', operationId: 'op1', operation, now,
});

describe('buildCalendarEvent', () => {
  it('publishes open and closed activities without the organiser', () => {
    for (const statut of ['ouvert', 'ferme']) {
      const event = buildCalendarEvent('calypso', 'op1', dive({ statut }));
      expect(event).toMatchObject({ summary: 'La Gombe', location: 'La Gombe' });
      expect(JSON.stringify(event)).not.toContain('Dupont');
    }
  });

  it.each([
    ['a cancelled activity', { statut: 'annule' }], ['a draft', { statut: 'brouillon' }],
    ['a deleted activity', { statut: 'supprime' }], ['a sale', { type: 'vente' }],
    ['an activity without date', { date_debut: null }],
  ])('hides %s', (_, changes) => {
    expect(buildCalendarEvent('calypso', 'op1', dive(changes))).toBeNull();
  });

  it('uses two hours when the end is missing or before the start', () => {
    for (const date_fin of [undefined, '2027-01-10T10:00:00Z']) {
      expect(buildCalendarEvent('calypso', 'op1', dive({ date_fin })).end.dateTime).toBe('2027-01-10T13:15:00.000Z');
    }
  });

  it('gives whole days an exclusive end, also across the clock change', () => {
    const event = buildCalendarEvent('calypso', 'op1', dive({
      date_debut: '2027-10-29T22:00:00Z', date_fin: '2027-10-31T23:00:00Z',
    }));
    expect(event).toMatchObject({ start: { date: '2027-10-30' }, end: { date: '2027-11-02' } });
  });

  describe('info document', () => {
    const url = 'https://firebasestorage.googleapis.com/v0/b/x/o/clubs%2Fcalypso%2Foperations%2Fop1%2Finfo.pdf?alt=media&token=t';
    const description = (changes) => buildCalendarEvent('calypso', 'op1', dive(changes)).description;

    it.each([['application/pdf', 'Voir le document (PDF)'], ['image/jpeg', 'Voir l’affiche']])('links a %s', (type, label) => {
      expect(description({ description: 'A & B\nC', info_document: { url, type } }))
        .toBe(`A &amp; B<br>C<br><br><a href="${url.replace('&', '&amp;')}">${label}</a>`);
    });

    it('ignores internal attachments and links from elsewhere', () => {
      expect(description({ documents_justificatifs: [{ url }] })).toBe('Carrière');
      for (const other of ['https://example.com/a.pdf', url.replace('op1', 'op2'), 'javascript:alert(1)', 'x', null]) {
        expect(description({ info_document: { url: other, type: 'application/pdf' } })).toBe('Carrière');
      }
    });
  });

  it('creates an id that Google accepts', () => {
    expect(googleEventId('calypso', 'W18tDLkzm42HwIjk9tre')).toMatch(/^[a-v0-9]{5,1024}$/);
  });
});

describe('publicText', () => {
  it('removes e-mail addresses, phone numbers and bank accounts', () => {
    const text = publicText('Info: jean@club.be ou +32 476 12 34 56 / 0476/12.34.56, compte BE68 5390 0754 7034.');
    expect(text).not.toMatch(/jean|476|5390/);
  });

  it('keeps ordinary dates, times, prices and depths', () => {
    const text = 'RDV 18/06/2027 à 14:00, retour 07/02/2027 14:00, 40 mètres, 34 lits, 125,50 €. Rue de Manensart 5, 6440 Froidchapelle';
    expect(publicText(text)).toBe(text);
  });
});

describe('syncOperation', () => {
  it('creates, updates, hides and reopens the same event', async () => {
    const calendar = fakeCalendar();
    expect(await sync(calendar, dive())).toBe('created');
    expect(await sync(calendar, dive())).toBe('unchanged');
    expect(await sync(calendar, dive({ titre: 'Vodelée' }))).toBe('updated');
    expect(await sync(calendar, dive({ statut: 'annule' }))).toBe('deleted');
    expect(await sync(calendar, undefined)).toBe('absent');
    expect(await sync(calendar, dive())).toBe('updated');
    expect(calendar.store.size).toBe(1);
  });

  it('does not add past activities', async () => {
    const calendar = fakeCalendar();
    expect(await sync(calendar, dive({ date_debut: '2026-12-01T10:00:00Z', date_fin: null }))).toBe('past');
    expect(calendar.store.size).toBe(0);
  });

  it('never changes an event without our marker', async () => {
    const manual = { id: googleEventId('calypso', 'op1'), status: 'confirmed', summary: 'Pol' };
    const calendar = fakeCalendar([manual]);
    await expect(sync(calendar, dive())).rejects.toThrow('does not manage');
    await expect(sync(calendar, undefined)).rejects.toThrow('does not manage');
    expect(calendar.store.get(manual.id)).toBe(manual);
  });

  it('retries on other Google errors by failing', async () => {
    const calendar = fakeCalendar();
    calendar.events.get.mockRejectedValue(Object.assign(new Error('quota'), { response: { status: 403 } }));
    await expect(sync(calendar, dive())).rejects.toThrow('quota');
  });
});

describe('reconcileCalendar', () => {
  const reconcile = (calendar, operations) => reconcileCalendar({
    db: fakeDb(operations), calendar, calendarId: 'agenda', clubId: 'calypso', now,
  });

  it('adds missing activities, removes hidden or deleted ones and keeps manual events', async () => {
    const manual = { id: 'manual', status: 'confirmed', summary: 'Réunion', end: { dateTime: '2027-02-01T10:00:00Z' } };
    const calendar = fakeCalendar([
      manual,
      buildCalendarEvent('calypso', 'cancelled', dive()),
      buildCalendarEvent('calypso', 'gone', dive()),
    ]);
    const counts = await reconcile(calendar, { fresh: dive(), cancelled: dive({ statut: 'annule' }) });
    expect(counts).toEqual({ created: 1, deleted: 2 });
    expect((await calendar.events.list()).data.items.map((event) => event.summary).sort()).toEqual(['La Gombe', 'Réunion']);
  });

  it('continues after one failure and then reports it', async () => {
    const calendar = fakeCalendar();
    const insert = calendar.events.insert.getMockImplementation();
    calendar.events.insert.mockImplementationOnce(async () => { throw new Error('boom'); }).mockImplementation(insert);
    await expect(reconcile(calendar, { a: dive(), b: dive() })).rejects.toThrow('a: boom');
    expect(calendar.store.size).toBe(1);
  });
});
