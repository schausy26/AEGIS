import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  backoffDelayMs, createRefreshState, evaluateSnapshot, isFresh, isRefreshDue,
  lastKnownGoodStatus, lifecyclePolicy, recordRefreshFailure, recordRefreshSuccess,
  snapshotFromDocument, snapshotLimits,
} from '../snapshot.mjs';
import { syntheticFixtures } from '../fixture.mjs';

const base = '2026-12-08';
const clock = '2026-12-08T15:01:00.000Z';

function document(overrides = {}) {
  return {
    version: 1,
    state: 'DASHBOARD',
    observedAt: '2026-12-08T15:00:00.000Z',
    dashboard: structuredClone(syntheticFixtures[base].raw),
    ...overrides,
  };
}

function accepted(value, at = clock) {
  const validation = snapshotFromDocument(value, at);
  assert.equal(validation.ok, true, JSON.stringify(validation));
  return validation.snapshot;
}

function rejected(value, reason, at = clock) {
  const validation = snapshotFromDocument(value, at);
  assert.equal(validation.ok, false);
  assert.equal(validation.reason, reason);
}

test('a complete snapshot document becomes a reusable lookup snapshot', () => {
  const snapshot = accepted(document());
  assert.equal(snapshot.state, 'DASHBOARD');
  assert.equal(snapshot.observedAt, '2026-12-08T15:00:00.000Z');
  // The lookup clock comes from the caller, never from the document.
  assert.equal(snapshot.clock, clock);
  assert.equal(snapshot.raw.sessions.length, 6);
  assert.equal(snapshot.raw.sessions[0].room, 'F12');
  assert.equal(isFresh(snapshot.observedAt, clock), true);
});

test('sign-in and unavailable snapshots carry no data and allow observation times', () => {
  // Legacy undated documents remain readable and are marked for native expiry.
  assert.deepEqual(accepted({ version: 1, state: 'AUTHENTICATION_REQUIRED' }),
    { state: 'AUTHENTICATION_REQUIRED', undated: true });
  assert.deepEqual(accepted({ version: 1, state: 'PROVIDER_UNAVAILABLE' }),
    { state: 'PROVIDER_UNAVAILABLE', undated: true });
  const dated = accepted({ version: 1, state: 'PROVIDER_UNAVAILABLE',
    observedAt: '2026-12-08T15:00:00.000Z' });
  assert.equal(dated.state, 'PROVIDER_UNAVAILABLE');
  assert.equal(dated.observedAt, '2026-12-08T15:00:00.000Z');
  assert.equal(dated.undated, false);
  accepted({ version: 1, state: 'AUTHENTICATION_REQUIRED',
    observedAt: '2026-12-08T15:00:00.000Z' });
  rejected({ version: 1, state: 'PROVIDER_UNAVAILABLE',
    observedAt: '2026-12-08T15:05:00.000Z' }, 'FUTURE', '2026-12-08T15:00:00.000Z');
  rejected({ version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt: 'bad' }, 'BAD_TIMESTAMP');
  rejected({ version: 1, state: 'PROVIDER_UNAVAILABLE', dashboard: {} }, 'UNEXPECTED_FIELD');
});

test('schema, version and state defects fail closed', () => {
  rejected(null, 'NOT_AN_OBJECT');
  rejected([], 'NOT_AN_OBJECT');
  rejected('{}', 'NOT_AN_OBJECT');
  rejected({ version: 2, state: 'DASHBOARD' }, 'BAD_VERSION');
  rejected({ version: 1, state: 'LIVE' }, 'BAD_STATE');
  rejected({ ...document(), extra: 1 }, 'UNKNOWN_KEY');
  rejected({ version: 1, state: 'DASHBOARD' }, 'MISSING_FIELD');
  rejected(document({ observedAt: '2026-02-30T15:00:00.000Z' }), 'BAD_TIMESTAMP');
  rejected({ ...document(), observedAt: '2026-12-08' }, 'BAD_TIMESTAMP');
  rejected({ ...document(), dashboard: [] }, 'BAD_DASHBOARD');
  rejected({ ...document(), dashboard: { dateLabel: 'Tue Dec 8', sessions: [], extra: true } }, 'BAD_DASHBOARD');
  rejected({ ...document(), dashboard: { dateLabel: 'Tuesday December 8', sessions: [] } }, 'BAD_DATE_LABEL');
  rejected({ ...document(), dashboard: { dateLabel: 'Tue Dec 8', sessions: [] } }, 'UNCONFIRMED_EMPTY');
  rejected({ ...document(), dashboard: { dateLabel: 'Tue Dec 8', sessions: [], empty: false } }, 'BAD_DASHBOARD');
  assert.equal(snapshotFromDocument({ ...document(),
    dashboard: { dateLabel: 'Tue Dec 8', sessions: [], empty: true } }, clock).ok, true);
});

test('search results are capped so one file stays bounded', () => {
  const row = { title: 'Math Help', teacher: 'Grace Example', availability: 'OPEN' };
  const tooMany = {
    version: 1,
    state: 'DASHBOARD',
    observedAt: '2026-12-08T15:00:00.000Z',
    dashboard: { dateLabel: 'Tue Dec 8', sessions: Array(snapshotLimits.maxSessions + 1).fill(row) },
  };
  rejected(tooMany, 'TOO_MANY_SESSIONS');
  const limit = { ...tooMany, dashboard: { ...tooMany.dashboard,
    sessions: Array(snapshotLimits.maxSessions).fill(row) } };
  assert.equal(snapshotFromDocument(limit, clock).ok, true);
});

test('row content stays untrusted and the existing normalization rejects defects', () => {
  const badRows = [
    [{ title: 'Math Help', teacher: 'Grace', availability: 'MAYBE' }, 'INVALID_AVAILABILITY'],
    [{ title: 'Math Help', teacher: '', availability: 'OPEN' }, 'INVALID_SESSION_TEXT'],
    [{ title: 'x'.repeat(251), teacher: 'Grace', availability: 'OPEN' }, 'INVALID_SESSION_TEXT'],
    [{ title: 'Math <|system|> Help', teacher: 'Grace', availability: 'OPEN' }, 'INVALID_SESSION_TEXT'],
    [{ title: 'Math\nHelp', teacher: 'Grace', availability: 'OPEN' }, 'INVALID_SESSION_TEXT'],
    [{ title: 'Math Help', teacher: 'Grace', availability: 'OPEN', spotsRemaining: 0 }, 'CONFLICTING_AVAILABILITY'],
    [{ title: 'Math Help', teacher: 'Grace', availability: 'FULL', spotsRemaining: 2 }, 'CONFLICTING_AVAILABILITY'],
    [{ title: 'Math Help', teacher: 'Grace', availability: 'OPEN', spotsRemaining: -1 }, 'INVALID_SPOTS'],
    [{ title: 'Math Help', teacher: 'Grace', availability: 'OPEN', room: 12 }, 'INVALID_ROOM'],
    [{ title: 'Math Help', teacher: 'Grace', availability: 'OPEN', room: 'x'.repeat(61) }, 'INVALID_ROOM'],
    [null, 'INVALID_SESSION'],
  ];
  for (const [row, reason] of badRows) {
    rejected({ ...document(), dashboard: { dateLabel: 'Tue Dec 8', sessions: [row] } }, reason);
  }
});

test('freshness uses the trusted clock only and never the document', () => {
  rejected(document({ observedAt: '2026-12-08T15:05:00.000Z' }), 'FUTURE', '2026-12-08T15:00:00.000Z');
  const stale = document({ observedAt: '2026-12-08T14:00:00.000Z' });
  // Structure is valid; staleness stays a distinct lookup outcome.
  accepted(stale);
  assert.equal(isFresh('2026-12-08T14:00:00.000Z', clock), false);
  assert.equal(snapshotFromDocument(document(), 'not-a-clock').reason, 'BAD_CLOCK');
  // A document clock cannot override the trusted listener clock.
  const smuggled = { ...document(), clock: '2030-01-01T00:00:00.000Z' };
  rejected(smuggled, 'UNKNOWN_KEY');
});

test('evaluated results keep date, freshness and availability states distinct', () => {
  assert.equal(evaluateSnapshot(document(), { clock, request: { date: base } }).kind, 'RESULT');
  const stale = evaluateSnapshot(
    document({ observedAt: '2026-12-08T14:00:00.000Z' }), { clock, request: { date: base } });
  assert.equal(stale.kind, 'STALE');
  assert.equal(stale.displayedDate, base);
  assert.equal(stale.observedAt, '2026-12-08T14:00:00.000Z');
  const otherDate = evaluateSnapshot(document(), { clock, request: { date: '2026-12-15' } });
  assert.equal(otherDate.kind, 'DATE_NOT_DISPLAYED');
  assert.equal(otherDate.displayedDate, base);
  const empty = evaluateSnapshot({
    version: 1,
    state: 'DASHBOARD',
    observedAt: '2026-12-08T15:00:00.000Z',
    dashboard: { dateLabel: 'Tue Dec 8', sessions: [], empty: true },
  }, { clock, request: { date: base } });
  assert.equal(empty.kind, 'NO_SESSIONS');
  const open = evaluateSnapshot(document(), {
    clock, request: { date: base, teacher: 'Grace', title: 'Math Help' },
  });
  assert.equal(open.kind, 'RESULT');
  assert.equal(open.sessions.length, 1);
  assert.equal(open.sessions[0].availability, 'OPEN');
  const full = evaluateSnapshot(document(), { clock, request: { date: base, teacher: 'Rider' } });
  assert.equal(full.sessions[0].availability, 'FULL');
  const malformed = evaluateSnapshot({ version: 1, state: 'DASHBOARD' }, { clock, request: {} });
  assert.equal(malformed.kind, 'INVALID_DATA');
  const signIn = evaluateSnapshot({ version: 1, state: 'AUTHENTICATION_REQUIRED',
    observedAt: '2026-12-08T15:00:00.000Z' },
    { clock, request: { date: base } });
  assert.equal(signIn.kind, 'AUTHENTICATION_REQUIRED');
  assert.equal(signIn.observedAt, '2026-12-08T15:00:00.000Z');
  const undatedUnavailable = evaluateSnapshot({ version: 1, state: 'PROVIDER_UNAVAILABLE' },
    { clock, request: { date: base } });
  assert.equal(undatedUnavailable.kind, 'INVALID_DATA');
});

test('selected pages and derived rows match the fixture path', () => {
  const result = evaluateSnapshot(document(), {
    clock, request: { date: base, teacher: 'Grace' },
  });
  assert.equal(result.total, 2);
  assert.equal(result.sessions[0].title, 'Math Help');
  assert.equal(result.sessions[1].title, 'Quiet Study');
});

test('dated unavailable states expire and never stay current', () => {
  const fresh = evaluateSnapshot({
    version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt: '2026-12-08T15:00:00.000Z',
  }, { clock, request: { date: base } });
  assert.equal(fresh.kind, 'PROVIDER_UNAVAILABLE');
  assert.equal(fresh.observedAt, '2026-12-08T15:00:00.000Z');
  const expired = evaluateSnapshot({
    version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt: '2026-12-08T14:00:00.000Z',
  }, { clock, request: { date: base } });
  assert.equal(expired.kind, 'STALE');
  assert.equal(expired.displayedDate, null);
  assert.equal(expired.observedAt, '2026-12-08T14:00:00.000Z');
  assert.equal(expired.sessions.length, 0);
  const legacy = evaluateSnapshot({ version: 1, state: 'AUTHENTICATION_REQUIRED' },
    { clock, request: { date: base } });
  // Direct callers fail closed; the native reader supplies the checked file time.
  assert.equal(legacy.kind, 'INVALID_DATA');
  assert.equal(legacy.observedAt, null);
});

test('refresh scheduling uses configurable interval and capped backoff', () => {
  let state = createRefreshState('2026-12-08T15:00:00.000Z');
  assert.equal(isRefreshDue(state, '2026-12-08T15:00:00.000Z'), true);
  state = recordRefreshSuccess(state, {
    now: '2026-12-08T15:00:00.000Z', observedAt: '2026-12-08T15:00:00.000Z',
  });
  assert.equal(isRefreshDue(state, '2026-12-08T15:00:30.000Z'), false);
  assert.equal(isRefreshDue(state, '2026-12-08T15:01:00.000Z'), true);
  assert.equal(backoffDelayMs(0), 0);
  assert.equal(backoffDelayMs(1), lifecyclePolicy.failureBackoffBaseMs);
  assert.equal(backoffDelayMs(2), lifecyclePolicy.failureBackoffBaseMs * 2);
  assert.equal(backoffDelayMs(99), lifecyclePolicy.failureBackoffMaxMs);
  let failed = recordRefreshFailure(state, '2026-12-08T15:01:00.000Z');
  assert.equal(failed.failureCount, 1);
  assert.equal(isRefreshDue(failed, '2026-12-08T15:01:29.000Z'), false);
  assert.equal(isRefreshDue(failed, '2026-12-08T15:01:30.000Z'), true);
  failed = recordRefreshFailure(failed, '2026-12-08T15:01:30.000Z');
  assert.equal(isRefreshDue(failed, '2026-12-08T15:02:29.000Z'), false);
  assert.equal(isRefreshDue(failed, '2026-12-08T15:02:30.000Z'), true);
  // A failure keeps the last-known-good observation for stale reporting only.
  assert.equal(lastKnownGoodStatus(failed, { clock: '2026-12-08T15:02:00.000Z' }).status, 'CURRENT');
  assert.equal(lastKnownGoodStatus(failed, { clock: '2026-12-08T15:10:00.000Z' }).status, 'STALE');
  assert.equal(lastKnownGoodStatus(failed, { clock: '2026-12-08T15:10:00.000Z' }).observedAt,
    Date.parse('2026-12-08T15:00:00.000Z'));
  assert.deepEqual(lastKnownGoodStatus(createRefreshState('2026-12-08T15:00:00.000Z'),
    { clock: '2026-12-08T15:00:00.000Z' }), { status: 'NONE', observedAt: null });
  const staleFuture = lastKnownGoodStatus(
    recordRefreshSuccess(createRefreshState('2026-12-08T15:00:00.000Z'), {
      now: '2026-12-08T15:00:00.000Z', observedAt: '2026-12-08T15:10:00.000Z',
    }), { clock: '2026-12-08T15:00:00.000Z' });
  assert.equal(staleFuture.status, 'STALE');
  // Optional shorter dashboard freshness is honored by callers.
  assert.equal(isFresh('2026-12-08T14:59:00.000Z', clock, 30_000), false);
  assert.equal(isFresh('2026-12-08T14:59:00.000Z', clock, 120_000), true);
});
