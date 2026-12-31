const crypto = require('crypto');

const TIME_ZONE = 'Europe/Brussels';
const SOURCE = 'calycompta';
const PUBLIC_STATUSES = new Set(['ouvert', 'ferme']);
const DEFAULT_DURATION_MS = 2 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;

const toDate = (value) => {
  if (!value) return null;
  const date = typeof value.toDate === 'function' ? value.toDate() : new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
};

function brusselsParts(date) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
    timeZone: TIME_ZONE, hourCycle: 'h23',
    year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
  }).formatToParts(date).map(({ type, value }) => [type, value]));
  return { day: `${parts.year}-${parts.month}-${parts.day}`, time: `${parts.hour}:${parts.minute}` };
}

const nextDay = (day) => new Date(Date.parse(`${day}T00:00:00Z`) + DAY_MS).toISOString().slice(0, 10);

/** The calendar is public: contact and bank details never leave CalyCompta. */
function publicText(value) {
  if (typeof value !== 'string') return '';
  return value
    .replace(/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g, '[…]')
    .replace(/\b[A-Z]{2}\d{2}(?:[ .-]?\d{4}){3,}\b/gi, '[…]')
    .replace(/(?:\+|\b00)\d{2}[\d ./()-]{7,}\d|\b(?!\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}\b)0\d(?:[ ./-]?\d){7,8}\b/g, '[…]')
    .trim();
}

const escapeHtml = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** Only the activity's own info document (poster or PDF) is public, never its internal attachments. */
function infoDocumentLink(operationId, document) {
  if (typeof document?.url !== 'string') return '';
  let url;
  try {
    url = new URL(document.url);
  } catch {
    return '';
  }
  if (url.protocol !== 'https:' || url.hostname !== 'firebasestorage.googleapis.com'
    || !url.pathname.includes(`operations%2F${operationId}%2F`)) return '';
  const label = String(document.type).startsWith('image/') ? 'Voir l’affiche' : 'Voir le document (PDF)';
  return `<a href="${escapeHtml(document.url)}">${label}</a>`;
}

/** Google shows descriptions as HTML once they contain a link. */
function publicDescription(operationId, operation) {
  const text = publicText(operation.description);
  const link = infoDocumentLink(operationId, operation.info_document);
  if (!link) return text;
  return [escapeHtml(text).replace(/\r?\n/g, '<br>'), link].filter(Boolean).join('<br><br>');
}

/** Google only accepts the base32hex alphabet (a-v, 0-9) in event ids. */
function googleEventId(clubId, operationId) {
  return `cal${crypto.createHash('sha256').update(`${clubId}/${operationId}`).digest('hex')}`;
}

/** Returns the Google event for a public activity, or null when it must not be shown. */
function buildCalendarEvent(clubId, operationId, operation) {
  if (operation?.type !== 'evenement' || !PUBLIC_STATUSES.has(operation.statut)) return null;
  const start = toDate(operation.date_debut);
  if (!start) return null;
  const storedEnd = toDate(operation.date_fin);
  const end = storedEnd && storedEnd >= start ? storedEnd : null;
  const startParts = brusselsParts(start);
  const allDay = startParts.time === '00:00';
  const timedEnd = end && end > start ? end : new Date(start.getTime() + DEFAULT_DURATION_MS);

  return {
    id: googleEventId(clubId, operationId),
    status: 'confirmed',
    summary: publicText(operation.titre) || 'Activité Calypso',
    description: publicDescription(operationId, operation),
    location: publicText(operation.lieu),
    start: allDay
      ? { date: startParts.day }
      : { dateTime: start.toISOString(), timeZone: TIME_ZONE },
    end: allDay
      ? { date: nextDay(end ? brusselsParts(end).day : startParts.day) }
      : { dateTime: timedEnd.toISOString(), timeZone: TIME_ZONE },
    extendedProperties: { private: { source: SOURCE, clubId, operationId } },
  };
}

const endsAt = (event) => Date.parse(event.end.dateTime || `${event.end.date}T00:00:00Z`);
const isManaged = (event) => event?.extendedProperties?.private?.source === SOURCE;

function sameEvent(existing, wanted) {
  const moment = (value) => value?.date || Date.parse(value?.dateTime);
  return existing.status === wanted.status
    && existing.summary === wanted.summary
    && (existing.description || '') === wanted.description
    && (existing.location || '') === wanted.location
    && moment(existing.start) === moment(wanted.start)
    && moment(existing.end) === moment(wanted.end);
}

const statusOf = (error) => Number(error?.response?.status || error?.status || error?.code);

async function getEvent(calendar, calendarId, eventId) {
  try {
    return (await calendar.events.get({ calendarId, eventId })).data;
  } catch (error) {
    if ([404, 410].includes(statusOf(error))) return null;
    throw error;
  }
}

async function removeEvent(calendar, calendarId, existing) {
  if (!existing || existing.status === 'cancelled') return 'absent';
  if (!isManaged(existing)) throw new Error('Refusing to delete an event that CalyCompta does not manage');
  try {
    await calendar.events.delete({ calendarId, eventId: existing.id, sendUpdates: 'none' });
  } catch (error) {
    if (![404, 410].includes(statusOf(error))) throw error;
  }
  return 'deleted';
}

/** Brings one activity in line. Safe to repeat: the Google id is derived from the activity. */
async function syncOperation({ calendar, calendarId, clubId, operationId, operation, now = Date.now() }) {
  const wanted = buildCalendarEvent(clubId, operationId, operation);
  const eventId = googleEventId(clubId, operationId);
  const existing = await getEvent(calendar, calendarId, eventId);
  if (!wanted) return removeEvent(calendar, calendarId, existing);

  if (!existing) {
    // Past activities stay as they are; only upcoming ones are added.
    if (endsAt(wanted) <= now) return 'past';
    try {
      await calendar.events.insert({ calendarId, requestBody: wanted, sendUpdates: 'none' });
      return 'created';
    } catch (error) {
      if (statusOf(error) !== 409) throw error;
    }
  } else {
    // A deleted Google event keeps its id but loses its private properties.
    if (existing.status !== 'cancelled' && !isManaged(existing)) {
      throw new Error('Refusing to overwrite an event that CalyCompta does not manage');
    }
    if (sameEvent(existing, wanted)) return 'unchanged';
    if (existing.status === 'cancelled' && endsAt(wanted) <= now) return 'past';
  }
  await calendar.events.update({ calendarId, eventId, requestBody: wanted, sendUpdates: 'none' });
  return 'updated';
}

async function listManagedUpcoming(calendar, calendarId, now) {
  const events = [];
  let pageToken;
  do {
    const { data } = await calendar.events.list({
      calendarId,
      timeMin: new Date(now).toISOString(),
      privateExtendedProperty: `source=${SOURCE}`,
      singleEvents: true,
      maxResults: 250,
      pageToken,
    });
    events.push(...(data.items || []));
    pageToken = data.nextPageToken;
  } while (pageToken);
  return events.filter(isManaged);
}

/** Repairs anything a trigger missed. Google events without our marker are never touched. */
async function reconcileCalendar({ db, calendar, calendarId, clubId, now = Date.now() }) {
  const operations = db.collection('clubs').doc(clubId).collection('operations');
  // Long activities can start well before today and still be running.
  const snapshot = await operations.where('date_debut', '>=', new Date(now - 31 * DAY_MS)).get();
  const counts = {};
  const errors = [];
  const run = async (operationId, operation) => {
    try {
      const result = await syncOperation({ calendar, calendarId, clubId, operationId, operation, now });
      counts[result] = (counts[result] || 0) + 1;
    } catch (error) {
      errors.push(`${operationId}: ${error.message}`);
    }
  };

  const seen = new Set();
  for (const doc of snapshot.docs) {
    seen.add(doc.id);
    // Only public activities need a call here; hidden ones are handled below if Google still shows them.
    if (buildCalendarEvent(clubId, doc.id, doc.data())) await run(doc.id, doc.data());
  }
  for (const event of await listManagedUpcoming(calendar, calendarId, now)) {
    const { operationId, clubId: owner } = event.extendedProperties.private;
    if (owner !== clubId || !operationId) continue;
    const current = snapshot.docs.find((doc) => doc.id === operationId)?.data()
      ?? (await operations.doc(operationId).get()).data();
    if (seen.has(operationId) && buildCalendarEvent(clubId, operationId, current)) continue;
    await run(operationId, current);
  }
  if (errors.length) throw new Error(`Calendar sync failed for ${errors.length} activities: ${errors.join('; ')}`);
  return counts;
}

module.exports = { buildCalendarEvent, googleEventId, publicText, reconcileCalendar, syncOperation };
