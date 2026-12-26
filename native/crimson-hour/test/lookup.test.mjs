import assert from 'node:assert/strict';
import { test } from 'node:test';
import { dashboardDate, lookup, validDate } from '../sessions.mjs';
import { interpretDashboard } from '../dashboard.mjs';
import {
  runLookup, selectPage, snapshotForDate, syntheticFixtures, staleAfterMs,
} from '../fixture.mjs';

const base = '2026-12-08';
const query = (date, extra = {}) => ({ date, ...extra });

function resultFor(request, page = 1) {
  return selectPage(runLookup(snapshotForDate(request.date), request), page);
}

function dashboardSnapshot(raw, observedAt, clock) {
  return { state: 'DASHBOARD', raw, observedAt, clock };
}

test('verified date and dashboard helpers keep original semantics', () => {
  assert.equal(validDate('2026-12-08'), true);
  assert.equal(validDate('2026-02-29'), false);
  assert.equal(validDate('2026-13-40'), false);
  assert.equal(dashboardDate('Tue Dec 8', new Date('2026-12-08T15:00:00Z')), base);
  assert.equal(dashboardDate('Wed Dec 8', new Date('2026-12-08T15:00:00Z')), null);
  const parsed = interpretDashboard(syntheticFixtures[base].raw,
    new Date(syntheticFixtures[base].observedAt));
  assert.equal(parsed.date, base);
  assert.equal(parsed.observedAt, syntheticFixtures[base].observedAt);
  assert.equal(lookup(parsed, { date: base, teacher: 'grace', title: 'math help' }).sessions.length, 1);
});

test('exact examples, changed filters, mixed case and combined multiword filters', () => {
  const all = resultFor(query(base));
  assert.equal(all.kind, 'RESULT');
  assert.equal(all.total, 6);
  assert.equal(all.sessions[0].title, 'Math Help');
  assert.equal(all.sessions[0].teacher, 'Grace Example');
  assert.equal(all.sessions[0].room, 'F12');
  assert.equal(all.sessions[0].availability, 'OPEN');
  assert.equal(all.sessions[0].spotsRemaining, 7);

  const grace = resultFor(query(base, { teacher: 'Grace' }));
  assert.equal(grace.total, 2);
  const math = resultFor(query(base, { title: 'Math Help' }));
  assert.equal(math.total, 2);
  const combined = resultFor(query(base, { teacher: 'Grace', title: 'Math Help' }));
  assert.equal(combined.total, 1);
  assert.equal(combined.sessions[0].teacher, 'Grace Example');

  const mixed = resultFor(query(base, { teacher: 'gRaCe', title: 'mAtH hElP' }));
  assert.deepEqual(mixed, combined);
  const changed = resultFor(query(base, { teacher: 'rider', title: 'math help' }));
  assert.equal(changed.total, 1);
  assert.notDeepEqual(changed.sessions[0], combined.sessions[0]);
  assert.equal(changed.sessions[0].availability, 'FULL');
  assert.equal(changed.sessions[0].room, null);

  const quiet = resultFor(query(base, { teacher: 'Grace', title: 'quiet' }));
  assert.equal(quiet.sessions[0].availability, 'OPEN');
  assert.equal(quiet.sessions[0].spotsRemaining, null);
  assert.equal(quiet.sessions[0].room, null);

  assert.equal(resultFor(query(base, { teacher: 'Smith' })).sessions[0].availability, 'UNAVAILABLE');
  assert.equal(resultFor(query(base, { teacher: 'Lee' })).sessions[0].availability, 'UNKNOWN');
});

test('pagination is deterministic and keeps the same filters', () => {
  const snapshot = snapshotForDate(base);
  const request = query(base, { teacher: 'Grace' });
  const first = selectPage(runLookup(snapshot, request), 1);
  const firstAgain = selectPage(runLookup(snapshot, request), 1);
  const second = selectPage(runLookup(snapshot, request), 2);
  assert.deepEqual(first, firstAgain);
  assert.equal(first.page, 1);
  assert.equal(first.total, 2);
  assert.equal(first.totalPages, 2);
  assert.equal(first.sessions[0].title, 'Math Help');
  assert.equal(second.page, 2);
  assert.equal(second.sessions[0].title, 'Quiet Study');
  assert.notDeepEqual(first.sessions, second.sessions);
  const out = selectPage(runLookup(snapshot, request), 3);
  assert.equal(out.kind, 'PAGE_OUT_OF_RANGE');
  assert.equal(out.sessions.length, 0);
  assert.equal(out.page, 3);
  assert.equal(out.total, 2);
});

test('multiple dates, confirmed empty date, no match and unobserved date stay distinct', () => {
  const other = resultFor(query('2026-12-09'));
  assert.equal(other.kind, 'RESULT');
  assert.equal(other.displayedDate, '2026-12-09');
  assert.equal(other.total, 2);
  assert.equal(other.sessions[0].title, 'Science Lab');

  const empty = resultFor(query('2026-12-11'));
  assert.equal(empty.kind, 'NO_SESSIONS');
  assert.equal(empty.displayedDate, '2026-12-11');
  // A confirmed empty day stays confirmed empty when filters are applied.
  assert.equal(resultFor(query('2026-12-11', { teacher: 'Grace' })).kind, 'NO_SESSIONS');
  assert.equal(resultFor(query('2026-12-11', { title: 'Math Help' })).kind, 'NO_SESSIONS');
  assert.equal(resultFor(query('2026-12-11', { teacher: 'Grace', title: 'Math Help' })).kind,
    'NO_SESSIONS');
  const emptyUnobserved = resultFor(query('2026-12-15', { teacher: 'Grace' }));
  assert.equal(emptyUnobserved.kind, 'DATE_NOT_DISPLAYED');
  assert.equal(emptyUnobserved.displayedDate, base);

  const none = resultFor(query(base, { teacher: 'Nobody' }));
  assert.equal(none.kind, 'NO_MATCH');
  assert.equal(none.displayedDate, base);

  const notDisplayed = resultFor(query('2026-12-15'));
  assert.equal(notDisplayed.kind, 'DATE_NOT_DISPLAYED');
  assert.equal(notDisplayed.displayedDate, base);
  assert.equal(notDisplayed.observedAt, syntheticFixtures[base].observedAt);
  assert.equal(notDisplayed.sessions.length, 0);
});

test('source date and original observation time stay intact independent of request date', () => {
  const snapshot = snapshotForDate(base);
  const same = runLookup(snapshot, query(base));
  const other = runLookup(snapshot, query('2026-12-15'));
  assert.equal(same.observedAt, syntheticFixtures[base].observedAt);
  assert.equal(other.observedAt, syntheticFixtures[base].observedAt);
  assert.equal(other.displayedDate, base);
  assert.equal(same.displayedDate, base);
});

test('stale, sign-in, invalid, conflicting and unavailable states fail closed and differ', () => {
  const freshRaw = syntheticFixtures[base].raw;
  const stale = runLookup(dashboardSnapshot(freshRaw,
    '2026-12-08T15:00:00.000Z',
    new Date(Date.parse('2026-12-08T15:00:00.000Z') + staleAfterMs + 1).toISOString()), query(base));
  assert.equal(stale.kind, 'STALE');
  assert.equal(stale.displayedDate, base);
  assert.equal(stale.observedAt, '2026-12-08T15:00:00.000Z');

  const signIn = runLookup({ state: 'AUTHENTICATION_REQUIRED' }, query(base));
  assert.equal(signIn.kind, 'AUTHENTICATION_REQUIRED');

  const unavailable = runLookup({ state: 'PROVIDER_UNAVAILABLE' }, query(base));
  assert.equal(unavailable.kind, 'PROVIDER_UNAVAILABLE');

  const badTimestamp = runLookup(dashboardSnapshot(freshRaw, 'not-a-date', '2026-12-08T15:00:00Z'), query(base));
  assert.equal(badTimestamp.kind, 'INVALID_DATA');
  const futureTimestamp = runLookup(dashboardSnapshot(freshRaw,
    '2026-12-08T15:05:00.000Z', '2026-12-08T15:00:00.000Z'), query(base));
  assert.equal(futureTimestamp.kind, 'INVALID_DATA');
  // Impossible calendar timestamps must be rejected, not normalized by Date.
  for (const [observedAt, clock] of [
    ['2026-02-30T15:00:00.000Z', '2026-03-01T15:01:00.000Z'],
    ['2026-04-31T15:00:00.000Z', '2026-05-01T15:01:00.000Z'],
    ['2026-13-08T15:00:00.000Z', '2026-12-08T15:01:00.000Z'],
    ['2026-12-08T24:00:00.000Z', '2026-12-08T15:01:00.000Z'],
    ['2026-12-08T15:00:00Z', '2026-12-08T15:60:00Z'],
    ['2026-12-08', '2026-12-08T15:01:00.000Z'],
  ]) {
    assert.equal(runLookup(dashboardSnapshot(freshRaw, observedAt, clock), query(base)).kind,
      'INVALID_DATA', observedAt + ' / ' + clock);
  }
  const staleFixture = resultFor(query('2026-12-12'));
  assert.equal(staleFixture.kind, 'STALE');
  assert.equal(staleFixture.displayedDate, '2026-12-12');
  assert.equal(staleFixture.observedAt, '2026-12-12T15:00:00.000Z');
  assert.equal(staleFixture.sessions.length, 0);

  const conflictOpen = {
    dateLabel: 'Tue Dec 8',
    sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 0 }],
  };
  assert.equal(runLookup(dashboardSnapshot(conflictOpen,
    syntheticFixtures[base].observedAt, syntheticFixtures[base].clock), query(base)).kind, 'INVALID_DATA');
  const conflictFull = {
    dateLabel: 'Tue Dec 8',
    sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'FULL', spotsRemaining: 3 }],
  };
  assert.equal(runLookup(dashboardSnapshot(conflictFull,
    syntheticFixtures[base].observedAt, syntheticFixtures[base].clock), query(base)).kind, 'INVALID_DATA');
  const badAvailability = {
    dateLabel: 'Tue Dec 8',
    sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'MAYBE', spotsRemaining: null }],
  };
  assert.equal(runLookup(dashboardSnapshot(badAvailability,
    syntheticFixtures[base].observedAt, syntheticFixtures[base].clock), query(base)).kind, 'INVALID_DATA');

  const unconfirmedEmpty = { dateLabel: 'Tue Dec 8', sessions: [] };
  assert.equal(runLookup(dashboardSnapshot(unconfirmedEmpty,
    syntheticFixtures[base].observedAt, syntheticFixtures[base].clock), query(base)).kind, 'INVALID_DATA');
  const invalidRaw = { invalid: true };
  assert.equal(runLookup(dashboardSnapshot(invalidRaw,
    syntheticFixtures[base].observedAt, syntheticFixtures[base].clock), query(base)).kind, 'INVALID_DATA');
});

test('all required lookup states are distinct', () => {
  const kinds = new Set([
    resultFor(query(base)).kind,
    resultFor(query(base, { teacher: 'Nobody' })).kind,
    resultFor(query('2026-12-11')).kind,
    resultFor(query('2026-12-15')).kind,
    resultFor(query(base), 99).kind,
    runLookup(dashboardSnapshot(syntheticFixtures[base].raw, '2026-12-08T15:00:00Z',
      '2026-12-08T16:00:00Z'), query(base)).kind,
    runLookup({ state: 'AUTHENTICATION_REQUIRED' }, query(base)).kind,
    runLookup(dashboardSnapshot({ invalid: true }, syntheticFixtures[base].observedAt,
      syntheticFixtures[base].clock), query(base)).kind,
    runLookup({ state: 'PROVIDER_UNAVAILABLE' }, query(base)).kind,
  ]);
  assert.deepEqual([...kinds].sort(), [
    'AUTHENTICATION_REQUIRED', 'DATE_NOT_DISPLAYED', 'INVALID_DATA', 'NO_MATCH',
    'NO_SESSIONS', 'PAGE_OUT_OF_RANGE', 'PROVIDER_UNAVAILABLE', 'RESULT', 'STALE',
  ]);
});

test('fixtures are clearly fictional and keep room optional', () => {
  const rows = syntheticFixtures[base].raw.sessions;
  assert.equal(rows.length, 6);
  const grace = rows.find(row => row.title === 'Math Help' && row.teacher === 'Grace Example');
  assert.equal(grace.room, 'F12');
  assert.equal(grace.spotsRemaining, 7);
  const ford = rows.find(row => row.teacher === 'Ford Example');
  assert.equal(ford.title, 'Robotics Lab');
  assert.equal(ford.spotsRemaining, 3);
  assert.ok(rows.some(row => row.room === null || row.room === undefined));
  assert.equal(syntheticFixtures['2026-12-10'].raw.sessions[0].title.includes('超長い'), true);
});
