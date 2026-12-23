/**
 * Daily payment check (08:20 Europe/Brussels, before the payment reminders).
 *
 * 1. Completes missing instalment lines on events with a payment plan (the
 *    backstop behind the ensureInstallmentLines triggers).
 * 2. Lists what a person must look at: registrations whose lines cannot be
 *    derived or whose total differs from the price, and every bank line the
 *    automatic matching could not handle, each with the reason.
 * 3. Stores the report on clubs/{clubId}/settings/payment_integrity and mails
 *    the administrator when a new item appeared, and every Monday while
 *    something is still open. This is a separate mail from the daily
 *    "transactions importées" report: it only speaks when the system doubts.
 *
 * Nothing is sent to members and no payment is booked here.
 */
const { onSchedule } = require('firebase-functions/v2/scheduler');
const admin = require('firebase-admin');
const { sendEmailWithConfig } = require('../utils/emailDelivery');
const { installmentLineProblems } = require('../inscription/installmentLines');
const { ensureInstallmentLinesForOperation } = require('./ensureInstallmentLines');

const TIME_ZONE = 'Europe/Brussels';
const APP_URL = 'https://caly.club';
const RECENT_DAYS = 90;
const REVIEW_STATUSES = ['manual_review', 'failed'];
const UNHANDLED_MATCH_OUTCOMES = ['manual_review', 'unmatched', 'blocked'];
const MAX_LISTED = 40;

const REVIEW_REASONS = {
  payment_code_amount_mismatch: 'Code de paiement reconnu, mais le montant ne correspond pas au montant demandé',
  payment_code_already_settled: 'Ce code de paiement est déjà réglé : paiement en double ?',
  failed: 'Le traitement automatique a échoué',
  blocked: 'Traitement bloqué après plusieurs essais',
  manual_review: 'Référence reconnue, mais l’attribution n’est pas certaine',
  unmatched: 'Aucune référence reconnue : le système ne sait pas à quoi relier cette ligne',
};

/** Pure: why the automatic matching left this bank line to a person, or null. */
function reviewReason(transaction) {
  if (transaction.reconcilie === true || transaction.parent_transaction_id || transaction.is_parent) return null;
  const known = REVIEW_REASONS[transaction.payment_review_reason];
  if (known) return { code: transaction.payment_review_reason, label: known };
  const detail = transaction.cotisation_review_reason || transaction.payment_review_reason;
  let code = null;
  if (transaction.allocation_status === 'failed') code = 'failed';
  else if (transaction.ponto_match_terminal === 'blocked') code = 'blocked';
  else if (transaction.allocation_status === 'manual_review'
    || transaction.ponto_match_terminal === 'manual_review' || detail) code = 'manual_review';
  else if (transaction.ponto_match_terminal === 'unmatched') code = 'unmatched';
  if (!code) return null;
  return { code, label: REVIEW_REASONS[code], ...(detail ? { detail: String(detail).slice(0, 120) } : {}) };
}

function toDate(value) {
  if (!value) return null;
  if (value instanceof Date) return value;
  if (typeof value.toDate === 'function') return value.toDate();
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? null : parsed;
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (char) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[char]));
}

function euro(cents) {
  return `${(Number(cents || 0) / 100).toFixed(2).replace('.', ',')} €`;
}

function personName(inscription) {
  return `${inscription.membre_prenom || ''} ${inscription.membre_nom || ''}`.trim() || 'Inconnu';
}

function isRecentOperation(operation, now) {
  if (['supprime', 'annule'].includes(operation.statut)) return false;
  const end = toDate(operation.date_fin) || toDate(operation.date_debut);
  return !end || end.getTime() >= now.getTime() - RECENT_DAYS * 24 * 60 * 60 * 1000;
}

/** Pure: the report for one club from already loaded data. */
function buildPaymentIntegrityReport({ operations, receipts, completed = [] }) {
  const problems = [];
  for (const operation of operations) {
    for (const inscription of operation.inscriptions) {
      for (const problem of installmentLineProblems(operation, inscription)) {
        problems.push({
          operation_id: operation.id,
          operation_title: operation.titre || operation.id,
          inscription_id: inscription.id,
          person: personName(inscription),
          ...problem,
        });
      }
    }
  }
  const items = [];
  const seen = new Set();
  for (const receipt of receipts) {
    const reason = reviewReason(receipt);
    if (!reason || seen.has(receipt.id)) continue;
    seen.add(receipt.id);
    const date = toDate(receipt.date_execution);
    items.push({
      id: receipt.id,
      date: date ? date.toISOString().slice(0, 10) : null,
      amount_cents: Math.round(Number(receipt.montant || 0) * 100),
      counterparty: String(receipt.contrepartie_nom || '').slice(0, 60),
      communication: String(receipt.communication || receipt.details || '').slice(0, 80),
      reason: reason.code,
      reason_label: reason.label,
      ...(reason.detail ? { reason_detail: reason.detail } : {}),
    });
  }
  items.sort((a, b) => String(b.date).localeCompare(String(a.date)) || a.id.localeCompare(b.id));
  const dates = items.map((item) => item.date).filter(Boolean).sort();
  return {
    plan_events: operations.length,
    completed,
    problems,
    review: {
      count: items.length,
      total_cents: items.reduce((sum, item) => sum + item.amount_cents, 0),
      oldest: dates.length ? dates[0] : null,
      items,
    },
  };
}

function reportKeys(report) {
  return [
    ...report.problems.map((problem) => `i:${problem.inscription_id}:${problem.code}`),
    ...report.review.items.map((item) => `t:${item.id}:${item.reason}`),
  ].sort();
}

function reportSignature(report) {
  return JSON.stringify(reportKeys(report));
}

/** Keys that were not in the previously stored report. */
function newReportKeys(report, previous) {
  const known = new Set(Array.isArray(previous?.keys) ? previous.keys : []);
  return reportKeys(report).filter((key) => !known.has(key));
}

function hasOpenItems(report) {
  return report.problems.length > 0 || report.review.count > 0;
}

/** Mail when something new happened, and on Monday while items stay open. */
function shouldSendReport(report, previous, now = new Date()) {
  if (report.completed.length > 0) return true;
  if (!hasOpenItems(report)) return false;
  if (newReportKeys(report, previous).length > 0) return true;
  const weekday = new Intl.DateTimeFormat('en-GB', { timeZone: TIME_ZONE, weekday: 'short' }).format(now);
  return weekday === 'Mon';
}

const PROBLEM_LABELS = {
  missing_lines: 'Tranches manquantes (à compléter à la main)',
  unknown_lines: 'Tranche qui n’existe plus dans le plan de paiement',
  total_differs_from_price: 'Total des tranches différent du prix',
};

function reviewRows(items) {
  return items.map((item) => `<tr>
      <td style="padding:6px 8px;border-top:1px solid #eee;white-space:nowrap;">${escapeHtml(item.date || '?')}</td>
      <td style="padding:6px 8px;border-top:1px solid #eee;white-space:nowrap;text-align:right;"><strong>${euro(item.amount_cents)}</strong></td>
      <td style="padding:6px 8px;border-top:1px solid #eee;">${escapeHtml(item.counterparty || '-')}<br>
        <span style="color:#666;">${escapeHtml(item.communication || '-')}</span><br>
        <span style="color:#b45309;">${escapeHtml(item.reason_label)}${item.reason_detail ? ` (${escapeHtml(item.reason_detail)})` : ''}</span>
        — <a href="${APP_URL}/transactions?openTransaction=${encodeURIComponent(item.id)}">ouvrir</a></td>
    </tr>`).join('');
}

function reviewTable(title, items) {
  if (items.length === 0) return '';
  const listed = items.slice(0, MAX_LISTED);
  const more = items.length - listed.length;
  return `<p style="font-size:14px;margin:18px 0 4px 0;"><strong>${escapeHtml(title)} (${items.length})</strong></p>
    <table style="width:100%;border-collapse:collapse;font-size:13px;">${reviewRows(listed)}</table>
    ${more > 0 ? `<p style="font-size:12px;color:#666;">… et ${more} autre(s), à voir dans CalyCompta.</p>` : ''}`;
}

function buildReportHtml(report, previous = null) {
  const fresh = new Set(newReportKeys(report, previous));
  const isNew = (item) => fresh.has(`t:${item.id}:${item.reason}`);
  const line = (text) => `<li style="margin:4px 0;">${text}</li>`;
  const completed = report.completed.map((item) => line(
    `${escapeHtml(item.person)} — ${escapeHtml(item.operation_title)}`)).join('');
  const problems = report.problems.map((problem) => line(
    `<a href="${APP_URL}/operations?selectedId=${encodeURIComponent(problem.operation_id)}">${escapeHtml(problem.operation_title)}</a>`
    + ` — ${escapeHtml(problem.person)} : ${escapeHtml(PROBLEM_LABELS[problem.code] || problem.code)}`
    + (problem.code === 'total_differs_from_price' ? ` (${euro(problem.due_cents)} / ${euro(problem.price_cents)})` : ''))).join('');
  const review = report.review.count > 0
    ? `<p style="font-size:14px;"><strong>${report.review.count} ligne(s) bancaire(s) que le système n’a pas su traiter seul</strong>, `
      + `la plus ancienne du ${escapeHtml(report.review.oldest || '?')}. Rien n’a été comptabilisé pour ces lignes : `
      + `elles attendent votre décision.</p>`
      + reviewTable('Nouveau depuis le dernier message', report.review.items.filter(isNew))
      + reviewTable('Toujours en attente', report.review.items.filter((item) => !isNew(item)))
    : '';
  return `<!DOCTYPE html><html lang="fr"><head><meta charset="utf-8"><title>Contrôle des paiements</title></head>
<body style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;background:#f5f5f5;margin:0;padding:24px;color:#111;">
  <div style="max-width:720px;margin:0 auto;background:#fff;border-radius:8px;padding:28px;border:1px solid #e5e5e5;">
    <h1 style="margin:0 0 12px 0;font-size:20px;">Contrôle quotidien des paiements</h1>
    ${review}
    ${problems ? `<p style="font-size:14px;margin-bottom:4px;"><strong>Inscriptions à contrôler</strong></p><ul style="font-size:14px;padding-left:18px;">${problems}</ul>` : ''}
    ${completed ? `<p style="font-size:14px;margin-bottom:4px;"><strong>Tranches complétées automatiquement</strong></p><ul style="font-size:14px;padding-left:18px;">${completed}</ul>` : ''}
    <p style="color:#888;font-size:12px;margin-top:24px;">Envoyé par la Cloud Function Calypso <code>paymentIntegrityCheck</code> (08:20 Europe/Bruxelles). Aucun membre n’est contacté.</p>
  </div>
</body></html>`;
}

async function checkClub(db, clubId, now) {
  const club = db.collection('clubs').doc(clubId);
  const operationsSnap = await club.collection('operations').where('payment_plan_enabled', '==', true).get();
  const operations = [];
  const completed = [];
  for (const doc of operationsSnap.docs) {
    const operation = { id: doc.id, ...doc.data() };
    if (!isRecentOperation(operation, now)) continue;
    const result = await ensureInstallmentLinesForOperation(db, doc.ref, 'paymentIntegrityCheck');
    const inscriptionsSnap = await doc.ref.collection('inscriptions').get();
    operation.inscriptions = inscriptionsSnap.docs.map((item) => ({ id: item.id, ...item.data() }));
    for (const item of result.completed) {
      const inscription = operation.inscriptions.find((candidate) => candidate.id === item.inscriptionId) || {};
      completed.push({
        operation_id: operation.id,
        operation_title: operation.titre || operation.id,
        inscription_id: item.inscriptionId,
        person: personName(inscription),
      });
    }
    operations.push(operation);
  }
  const bank = club.collection('bank_transactions');
  const [byAllocation, byMatchOutcome] = await Promise.all([
    bank.where('allocation_status', 'in', REVIEW_STATUSES).get(),
    bank.where('ponto_match_terminal', 'in', UNHANDLED_MATCH_OUTCOMES).get(),
  ]);
  const receipts = [...byAllocation.docs, ...byMatchOutcome.docs].map((doc) => ({ id: doc.id, ...doc.data() }));
  return buildPaymentIntegrityReport({ operations, receipts, completed });
}

async function sendReport(db, clubId, report, previous) {
  // Loaded lazily: the reminder module pulls in the template machinery.
  const { getAdminEmailContext, ADMIN_NOTIFICATION_EMAIL } = require('../notifications/eventPaymentReminder');
  const context = await getAdminEmailContext(db, clubId);
  if (!context) {
    console.warn(`[paymentIntegrityCheck] No deliverable email config for ${clubId}; report not mailed`);
    return false;
  }
  const open = report.problems.length + report.review.count;
  const fresh = newReportKeys(report, previous).length;
  await sendEmailWithConfig(context.deliveryConfig, {
    to: ADMIN_NOTIFICATION_EMAIL,
    subject: open > 0
      ? `Calypso — ${open} paiement(s) à décider${fresh > 0 ? ` (${fresh} nouveau(x))` : ''}`
      : 'Calypso — tranches complétées automatiquement',
    html: buildReportHtml(report, previous),
    headers: {
      'X-CalyMob-Notification': 'payment_integrity_check',
      'X-CalyMob-Club-Id': clubId,
    },
  });
  return true;
}

async function runPaymentIntegrityCheck(db, now = new Date()) {
  const clubs = await db.collection('clubs').get();
  const results = [];
  for (const clubDoc of clubs.docs) {
    try {
      const reportRef = clubDoc.ref.collection('settings').doc('payment_integrity');
      const [report, previousSnap] = await Promise.all([checkClub(db, clubDoc.id, now), reportRef.get()]);
      const previous = previousSnap.exists ? previousSnap.data() : null;
      let mailed = false;
      if (shouldSendReport(report, previous, now)) {
        try {
          mailed = await sendReport(db, clubDoc.id, report, previous);
        } catch (error) {
          console.error(`[paymentIntegrityCheck] Mail failed for ${clubDoc.id}`, error);
        }
      }
      await reportRef.set({
        ...report,
        signature: reportSignature(report),
        // Only moves forward when the mail left, so a failed mail is retried.
        ...(mailed || !previous ? { keys: mailed ? reportKeys(report) : [] } : {}),
        checked_at: admin.firestore.FieldValue.serverTimestamp(),
        ...(mailed ? { mailed_at: admin.firestore.FieldValue.serverTimestamp() } : {}),
      }, { merge: true });
      results.push({ clubId: clubDoc.id, problems: report.problems.length, review: report.review.count, completed: report.completed.length, mailed });
    } catch (error) {
      console.error(`[paymentIntegrityCheck] Club ${clubDoc.id} failed`, error);
    }
  }
  console.log('[paymentIntegrityCheck]', JSON.stringify(results));
  return results;
}

const paymentIntegrityCheck = onSchedule(
  { schedule: '20 8 * * *', timeZone: TIME_ZONE, region: 'europe-west1' },
  async () => { await runPaymentIntegrityCheck(admin.firestore()); },
);

module.exports = {
  buildPaymentIntegrityReport,
  buildReportHtml,
  newReportKeys,
  paymentIntegrityCheck,
  reviewReason,
  reportSignature,
  runPaymentIntegrityCheck,
  shouldSendReport,
};
