const admin = require('firebase-admin');
const { FieldValue } = require('firebase-admin/firestore');
const { collectTokensAndMembers, sendNotificationsWithBadge, filterByPreference } = require('../utils/badge-helper');

async function sendNewOperationPush(event, snapshot, operation) {
  const { clubId, operationId } = event.params;

  // 1. Only notify for actual events (not cotisations, dons, etc.)
  const type = operation.type;
  if (type !== 'evenement') {
    console.log(`Operation type is '${type}', not 'evenement' — skipping notification`);
    return null;
  }

  // 2. Only notify for outdoor events (plongee or sortie)
  const category = operation.event_category || operation.categorie;
  if (!category || (category !== 'plongee' && category !== 'sortie')) {
    console.log(`Event category is '${category}' — not an outdoor event, skipping notification`);
    return null;
  }

  // 2bis. Migration/backfill guard.
  // See CODEX_STATUS.md sessie-historiek 2026-04-17 (A3 incident).
  // Skip the push when this document is a backfill import or an event
  // whose start date has already passed — in both cases an alert to all
  // members would be wrong.
  const description = String(operation.description || '');
  if (description.includes('Importé depuis') || operation.migration_source || operation._backfill === true) {
    console.log(`Skipping push: operation marked as import/migration (description match or migration_source flag)`);
    return null;
  }
  const dateDebutRaw = operation.date_debut;
  const dateDebut = dateDebutRaw && dateDebutRaw.toDate ? dateDebutRaw.toDate() : dateDebutRaw;
  const triggerTime = event.time ? new Date(event.time) : new Date();
  if (dateDebut && new Date(dateDebut).getTime() < triggerTime.getTime()) {
    console.log(`Skipping push: date_debut (${new Date(dateDebut).toISOString()}) is before trigger time (${triggerTime.toISOString()}) — likely backfill or historical record`);
    return null;
  }

  const eventTitle = operation.titre || operation.title || 'Nouvel événement';
  const lieu = operation.lieu || 'Lieu à confirmer';

  // 3. Format date for notification body
  let formattedDate = '';
  if (dateDebut) {
    formattedDate = new Date(dateDebut).toLocaleDateString('fr-BE', {
      weekday: 'long',
      day: 'numeric',
      month: 'long',
      year: 'numeric',
    });
  }

  // 4. Get all club members with the app installed
  const senderId = operation.created_by || operation.sender_id;

  const db = admin.firestore();
  const membersSnapshot = await db
    .collection('clubs')
    .doc(clubId)
    .collection('members')
    .where('app_installed', '==', true)
    .get();

  if (membersSnapshot.empty) {
    console.log('No members with app installed found, skipping notification');
    return null;
  }

  // Filter by notification preferences
  const memberDocs = filterByPreference(membersSnapshot.docs, 'new_events');

  // Collect tokens and members (exclude creator)
  const { tokens, memberTokenGroups } = collectTokensAndMembers(memberDocs, senderId);

  if (tokens.length === 0) {
    console.log('No FCM tokens found, skipping notification');
    return null;
  }

  // 5. Prepare the notification payload
  const isPlongee = category === 'plongee';
  const emoji = isPlongee ? '🤿' : '📅';
  const notificationTitle = `${emoji} Nouvelle sortie : ${eventTitle}`;
  const notificationBody = formattedDate
    ? `${formattedDate} — ${lieu}`
    : lieu;

  const basePayload = {
    notification: {
      title: notificationTitle,
      body: notificationBody,
    },
    data: {
      type: 'new_operation',
      club_id: clubId,
      operation_id: operationId,
      click_action: 'FLUTTER_NOTIFICATION_CLICK',
    },
    android: {
      priority: 'high',
      notification: {
        channelId: 'event_messages',
        priority: 'high',
        sound: 'default',
      },
    },
    apns: {
      headers: {
        'apns-priority': '10',
        'apns-expiration': '0',
      },
      payload: {
        aps: {
          alert: {
            title: notificationTitle,
            body: notificationBody,
          },
          sound: 'default',
          'content-available': 1,
        },
      },
    },
  };

  // Claim on the current document so repeated and concurrent deliveries agree.
  const ref = snapshot.ref;
  const claimed = await db.runTransaction(async (transaction) => {
    const current = await transaction.get(ref);
    if (!current.exists || Object.hasOwn(current.data(), 'new_event_push_sent_at')) {
      return false;
    }
    transaction.update(ref, { new_event_push_sent_at: FieldValue.serverTimestamp() });
    return true;
  });
  if (!claimed) return null;

  console.log(`Sending new event notification to ${tokens.length} devices`);

  try {
    // A new-event alert is not an unread discussion item: recipients are
    // not registered yet and there is no conversation cursor to clear.
    // Send it without incrementing event_messages; the mode-aware helper
    // preserves the existing badge authority (legacy or canonical).
    const { successCount, failureCount } = await sendNotificationsWithBadge(
      clubId,
      memberTokenGroups,
      basePayload,
      'new_events',
    );

    console.log(`New event notifications sent: ${successCount} success, ${failureCount} failures`);
    return { success: successCount, failure: failureCount };
  } catch (error) {
    try {
      await ref.update({ new_event_push_sent_at: FieldValue.delete() });
    } catch (cleanupError) {
      console.error('Error clearing new event push marker:', cleanupError);
    }
    console.error('Error sending new event notification:', error);
    throw error;
  }
}

module.exports = { sendNewOperationPush };
