const admin = require('firebase-admin');
const { onDocumentWritten } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { buildCalendarEvent, reconcileCalendar, syncOperation } = require('./publicCalendar');

const CLUB_ID = 'calypso';
// Dedicated identity: read-only on Firestore, and only the calendars shared with it.
const runtime = {
  region: 'europe-west1',
  serviceAccount: 'calypso-agenda@calycompta.iam.gserviceaccount.com',
  memory: '512MiB',
  maxInstances: 1,
};

/** settings/public_calendar: { enabled: boolean, calendar_id: string } */
async function activeCalendarId(db, clubId) {
  const settings = (await db.doc(`clubs/${clubId}/settings/public_calendar`).get()).data();
  const id = typeof settings?.calendar_id === 'string' ? settings.calendar_id.trim() : '';
  return settings?.enabled === true && id ? id : null;
}

function calendarClient() {
  const { google } = require('googleapis');
  return google.calendar({
    version: 'v3',
    auth: new google.auth.GoogleAuth({ scopes: ['https://www.googleapis.com/auth/calendar.events'] }),
  });
}

const onOperationWrittenSyncCalendar = onDocumentWritten(
  { ...runtime, document: 'clubs/{clubId}/operations/{operationId}', retry: true },
  async (event) => {
    const { clubId, operationId } = event.params;
    if (clubId !== CLUB_ID) return;
    // Give up after a day; the hourly reconciliation takes over.
    if (Date.now() - Date.parse(event.time) > 24 * 60 * 60 * 1000) return;
    const view = (snapshot) => JSON.stringify(
      snapshot?.exists ? buildCalendarEvent(clubId, operationId, snapshot.data()) : null,
    );
    if (view(event.data?.before) === view(event.data?.after)) return;

    const db = admin.firestore();
    const calendarId = await activeCalendarId(db, clubId);
    if (!calendarId) return;
    // Deliveries can arrive late or out of order: always use the current activity.
    const operation = (await db.doc(`clubs/${clubId}/operations/${operationId}`).get()).data();
    const result = await syncOperation({ calendar: calendarClient(), calendarId, clubId, operationId, operation });
    console.log('[publicCalendar]', operationId, result);
  },
);

const reconcilePublicCalendar = onSchedule(
  { ...runtime, schedule: 'every 60 minutes', timeZone: 'Europe/Brussels', timeoutSeconds: 300 },
  async () => {
    const db = admin.firestore();
    const calendarId = await activeCalendarId(db, CLUB_ID);
    if (!calendarId) return;
    const counts = await reconcileCalendar({ db, calendar: calendarClient(), calendarId, clubId: CLUB_ID });
    console.log('[publicCalendar] reconciled', JSON.stringify(counts));
  },
);

module.exports = { onOperationWrittenSyncCalendar, reconcilePublicCalendar };
