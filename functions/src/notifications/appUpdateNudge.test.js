jest.mock('firebase-functions/v2/scheduler', () => ({ onSchedule: (_options, handler) => handler }));
jest.mock('firebase-admin', () => ({ firestore: Object.assign(() => ({}), { FieldValue: { serverTimestamp: () => 'ts' } }), messaging: () => ({}) }));
jest.mock('../utils/badge-helper', () => ({ removeInvalidTokens: jest.fn() }));

const { _test } = require('./appUpdateNudge');

const HOUR = 60 * 60 * 1000;
const member = (id, data) => ({
  id,
  data: { app_installed: true, app_platform: 'ios', app_version: '1.30.10', fcm_tokens: [`token-${id}`], ...data },
});

describe('version helpers', () => {
  test('compares numerically, not as text', () => {
    expect(_test.isNewer('1.31.2', '1.30.10')).toBe(true);
    expect(_test.isNewer('1.30.10', '1.30.9')).toBe(true);
    expect(_test.isNewer('1.31.2', '1.31.2')).toBe(false);
    expect(_test.isNewer('1.30.9', '1.31.0')).toBe(false);
  });

  test('never treats an unknown version as outdated', () => {
    expect(_test.isNewer('1.31.2', 'unknown')).toBe(false);
    expect(_test.isNewer('1.31.2', undefined)).toBe(false);
    expect(_test.isNewer(null, '1.30.0')).toBe(false);
  });

  test('reads the store pages', () => {
    expect(_test.parsePlayStoreVersion('x[[["1.31.2"]],y')).toBe('1.31.2');
    expect(_test.parsePlayStoreVersion('nothing here')).toBeNull();
    expect(_test.parseAppStoreVersion({ results: [{ version: '1.31.2' }] })).toBe('1.31.2');
    expect(_test.parseAppStoreVersion({ results: [] })).toBeNull();
  });
});

describe('planPlatform', () => {
  const now = Date.UTC(2026, 11, 20, 10);

  test('a version seen for the first time only starts the clock', () => {
    const plan = _test.planPlatform({ version: '1.31.1', firstSeenMs: now - 100 * HOUR }, '1.31.2', now);
    expect(plan.state).toEqual({ version: '1.31.2', firstSeenMs: now });
    expect(plan.nudgeVersion).toBeNull();
  });

  test('reminds once the version has been live for about a day', () => {
    const early = _test.planPlatform({ version: '1.31.2', firstSeenMs: now - 19 * HOUR }, '1.31.2', now);
    expect(early.nudgeVersion).toBeNull();
    const due = _test.planPlatform({ version: '1.31.2', firstSeenMs: now - 20 * HOUR }, '1.31.2', now);
    expect(due.nudgeVersion).toBe('1.31.2');
  });

  test('an unreachable store changes nothing', () => {
    const previous = { version: '1.31.2', firstSeenMs: now - 50 * HOUR };
    expect(_test.planPlatform(previous, null, now)).toEqual({ state: previous, nudgeVersion: null });
  });
});

describe('selectRecipients', () => {
  const due = { ios: '1.31.2' };

  test('reminds members behind on a due platform, once per version', () => {
    const members = [
      member('behind', {}),
      member('current', { app_version: '1.31.2' }),
      member('android', { app_platform: 'android' }),
      member('muted', { notifications_enabled: false }),
      member('no-token', { fcm_tokens: [] }),
      member('not-installed', { app_installed: false }),
      member('unknown-version', { app_version: 'unknown' }),
      member('reminded', {}),
      member('reminded-older', {}),
    ];
    const recipients = _test.selectRecipients(members, due, { reminded: '1.31.2', 'reminded-older': '1.31.1' });
    expect(recipients.map((r) => r.id)).toEqual(['behind', 'reminded-older']);
    expect(recipients[0]).toEqual({ id: 'behind', version: '1.31.2', tokens: ['token-behind'] });
  });

  test('each platform is compared with its own store', () => {
    const members = [member('a', { app_platform: 'android', app_version: '1.31.2' }), member('i', { app_version: '1.31.2' })];
    const recipients = _test.selectRecipients(members, { ios: '1.31.3', android: '1.31.2' }, {});
    expect(recipients.map((r) => r.id)).toEqual(['i']);
  });

  test('merges the legacy single token without duplicates', () => {
    const recipients = _test.selectRecipients([member('m', { fcm_tokens: ['t1'], fcm_token: 't1' })], due, {});
    expect(recipients[0].tokens).toEqual(['t1']);
  });
});

test('the message names the version and stays polite about being up to date', () => {
  const message = _test.buildMessage('1.31.2');
  expect(message.notification.body).toContain('1.31.2');
  expect(message.notification.body).toContain("Si ce n'est pas déjà fait");
  expect(message.data).toEqual({ type: 'app_update', version: '1.31.2' });
});
