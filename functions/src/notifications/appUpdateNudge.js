/**
 * Cloud Function: remind members who are still on an older CalyMob version.
 *
 * Runs once a day. It reads the version that is really live on each store
 * (same sources as the app itself), waits about a day after a new version
 * appears so automatic updates and the in-app prompt get their chance, and
 * then sends ONE push per member per version to those still behind.
 *
 * It never relies on settings/app_version: each platform is compared with its
 * own store, so Android members are not told about an iOS-only release.
 */

const { onSchedule } = require('firebase-functions/v2/scheduler');
const admin = require('firebase-admin');
const { removeInvalidTokens } = require('../utils/badge-helper');

const IOS_LOOKUP_BASE = 'https://itunes.apple.com/lookup?id=6755293289&country=be';
const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=club.caly.calymob&hl=en';
const STATE_DOC = 'settings/app_update_nudge';
const WAIT_BEFORE_NUDGE_MS = 20 * 60 * 60 * 1000;
const PLATFORMS = ['ios', 'android'];

/** "1.31.2" -> [1, 31, 2]; null when it is not a plain X.Y.Z version. */
function parseVersion(value) {
  if (typeof value !== 'string') return null;
  const match = value.trim().match(/^(\d+)\.(\d+)\.(\d+)$/);
  return match ? match.slice(1).map(Number) : null;
}

/** True only when both are valid versions and `candidate` is newer. */
function isNewer(candidate, current) {
  const a = parseVersion(candidate);
  const b = parseVersion(current);
  if (!a || !b) return false;
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] > b[i];
  }
  return false;
}

function parsePlayStoreVersion(html) {
  const match = typeof html === 'string' && html.match(/\[\[\["(\d+\.\d+\.\d+)"\]\]/);
  return match ? match[1] : null;
}

function parseAppStoreVersion(json) {
  const version = json && Array.isArray(json.results) && json.results[0] && json.results[0].version;
  return parseVersion(version) ? version : null;
}

/**
 * Decide, per platform, whether today is a nudge day and what the new state is.
 * A version seen for the first time only starts the clock.
 */
function planPlatform(previous, storeVersion, nowMs) {
  if (!parseVersion(storeVersion)) return { state: previous || null, nudgeVersion: null };
  const sameVersion = previous && previous.version === storeVersion;
  const firstSeenMs = sameVersion && Number.isFinite(previous.firstSeenMs) ? previous.firstSeenMs : nowMs;
  const due = nowMs - firstSeenMs >= WAIT_BEFORE_NUDGE_MS;
  return {
    state: { version: storeVersion, firstSeenMs },
    nudgeVersion: due ? storeVersion : null,
  };
}

function memberTokens(member) {
  const tokens = Array.isArray(member.fcm_tokens) ? member.fcm_tokens : [];
  const all = member.fcm_token ? [...tokens, member.fcm_token] : tokens;
  return [...new Set(all.filter((token) => typeof token === 'string' && token.length > 0))];
}

/**
 * Members to remind: app installed, notifications not switched off, a push
 * token, a known older version on a platform that has a due version, and not
 * yet reminded for that version.
 */
function selectRecipients(members, nudgeVersions, alreadyNudged) {
  const recipients = [];
  for (const { id, data } of members) {
    if (!data || data.app_installed !== true) continue;
    if (data.notifications_enabled === false) continue;
    const platform = typeof data.app_platform === 'string' ? data.app_platform.toLowerCase() : '';
    const version = nudgeVersions[platform];
    if (!version || !isNewer(version, data.app_version)) continue;
    if (alreadyNudged[id] === version) continue;
    const tokens = memberTokens(data);
    if (tokens.length === 0) continue;
    recipients.push({ id, version, tokens });
  }
  return recipients;
}

function buildMessage(version) {
  return {
    notification: {
      title: 'CalyMob : nouvelle version',
      body: `La version ${version} est disponible. Si ce n'est pas déjà fait, mettez l'application à jour.`,
    },
    data: { type: 'app_update', version },
  };
}

async function fetchStoreVersions(fetchImpl = fetch) {
  const versions = { ios: null, android: null };
  try {
    // Unieke query per aanvraag: Apple's CDN bewaart het antwoord per exacte URL.
    const response = await fetchImpl(`${IOS_LOOKUP_BASE}&_=${Date.now()}`, {
      signal: AbortSignal.timeout(10000),
    });
    if (response.ok) versions.ios = parseAppStoreVersion(await response.json());
  } catch (error) {
    console.warn(`App Store lookup failed: ${error.message}`);
  }
  try {
    const response = await fetchImpl(PLAY_STORE_URL, {
      headers: { 'User-Agent': 'Mozilla/5.0' },
      signal: AbortSignal.timeout(10000),
    });
    if (response.ok) versions.android = parsePlayStoreVersion(await response.text());
  } catch (error) {
    console.warn(`Play Store lookup failed: ${error.message}`);
  }
  return versions;
}

async function runAppUpdateNudge({ db = admin.firestore(), messaging = admin.messaging(), now = new Date(), fetchImpl } = {}) {
  const stateRef = db.doc(STATE_DOC);
  const stateSnapshot = await stateRef.get();
  const previous = stateSnapshot.exists ? stateSnapshot.data() || {} : {};
  if (previous.enabled === false) {
    console.log('App update nudge is switched off (settings/app_update_nudge.enabled == false).');
    return { sent: 0, skipped: 'disabled' };
  }

  const storeVersions = await fetchStoreVersions(fetchImpl);
  const nudgeVersions = {};
  const nextState = { ...previous, checkedAt: admin.firestore.FieldValue.serverTimestamp() };
  for (const platform of PLATFORMS) {
    const plan = planPlatform(previous[platform], storeVersions[platform], now.getTime());
    if (plan.state) nextState[platform] = plan.state;
    if (plan.nudgeVersion) nudgeVersions[platform] = plan.nudgeVersion;
  }
  await stateRef.set(nextState, { merge: true });
  console.log(`Store versions: ${JSON.stringify(storeVersions)}; due: ${JSON.stringify(nudgeVersions)}`);
  if (Object.keys(nudgeVersions).length === 0) return { sent: 0, skipped: 'nothing-due' };

  let sent = 0;
  const clubs = await db.collection('clubs').get();
  for (const club of clubs.docs) {
    const clubId = club.id;
    const [membersSnapshot, nudgedSnapshot] = await Promise.all([
      db.collection(`clubs/${clubId}/members`).where('app_installed', '==', true).get(),
      db.collection(`clubs/${clubId}/app_update_nudges`).get(),
    ]);
    const alreadyNudged = {};
    nudgedSnapshot.forEach((doc) => { alreadyNudged[doc.id] = (doc.data() || {}).version; });
    const members = membersSnapshot.docs.map((doc) => ({ id: doc.id, data: doc.data() }));
    const recipients = selectRecipients(members, nudgeVersions, alreadyNudged);
    console.log(`Club ${clubId}: ${recipients.length} member(s) to remind.`);

    for (const recipient of recipients) {
      try {
        const result = await messaging.sendEachForMulticast({
          tokens: recipient.tokens,
          ...buildMessage(recipient.version),
        });
        removeInvalidTokens(clubId, recipient.id, recipient.tokens, result.responses);
        if (result.successCount > 0) {
          sent += 1;
          // Kept outside the member document on purpose: no member triggers fire.
          await db.doc(`clubs/${clubId}/app_update_nudges/${recipient.id}`).set({
            version: recipient.version,
            sentAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }
      } catch (error) {
        console.error(`App update nudge failed for ${recipient.id}: ${error.message}`);
      }
    }
  }
  return { sent };
}

exports.appUpdateNudge = onSchedule(
  {
    schedule: '0 11 * * *', // every day at 11:00
    timeZone: 'Europe/Brussels',
    region: 'europe-west1',
  },
  async () => {
    const result = await runAppUpdateNudge();
    console.log(`App update nudge finished: ${JSON.stringify(result)}`);
  },
);

exports._test = {
  parseVersion,
  isNewer,
  parsePlayStoreVersion,
  parseAppStoreVersion,
  planPlatform,
  selectRecipients,
  buildMessage,
  WAIT_BEFORE_NUDGE_MS,
};
