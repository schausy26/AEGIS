import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  createMockPortalProvider, observationToDocument, providerObservationStates,
  readProviderObservation,
} from '../provider.mjs';
import { syntheticFixtures } from '../fixture.mjs';

const clock = '2026-12-08T15:01:00.000Z';
const dashboard = {
  dateLabel: 'Tue Dec 8',
  sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 7 }],
};

test('all provider states are distinct and converted with observation times', () => {
  assert.deepEqual(providerObservationStates,
    ['UNAUTHENTICATED', 'UNAVAILABLE', 'STALE', 'EMPTY', 'POPULATED']);

  const unauthenticated = observationToDocument({ state: 'UNAUTHENTICATED' }, { clock });
  assert.equal(unauthenticated.ok, true);
  assert.equal(unauthenticated.document.state, 'AUTHENTICATION_REQUIRED');
  assert.equal(unauthenticated.document.observedAt, clock);

  const unavailable = observationToDocument({ state: 'UNAVAILABLE' }, { clock });
  assert.equal(unavailable.ok, true);
  assert.equal(unavailable.document.state, 'PROVIDER_UNAVAILABLE');
  assert.equal(unavailable.document.observedAt, clock);

  const stale = observationToDocument({ state: 'STALE' }, { clock });
  assert.deepEqual(stale, { ok: false, reason: 'STALE_OBSERVATION' });

  const empty = observationToDocument({
    state: 'EMPTY', dateLabel: 'Fri Dec 11', sessions: [],
  }, { clock });
  assert.equal(empty.ok, true);
  assert.equal(empty.document.state, 'DASHBOARD');
  assert.equal(empty.document.dashboard.empty, true);
  assert.equal(empty.snapshot.undated, undefined);

  const populated = observationToDocument({ state: 'POPULATED', ...dashboard }, { clock });
  assert.equal(populated.ok, true);
  assert.equal(populated.document.dashboard.sessions.length, 1);
  assert.equal(populated.document.observedAt, clock);
});

test('observations reject credentials, unknown keys and inconsistent states', () => {
  for (const observation of [
    { state: 'POPULATED', ...dashboard, cookies: 'secret' },
    { state: 'POPULATED', ...dashboard, authorization: 'Bearer x' },
    { state: 'POPULATED', ...dashboard, headers: {} },
    { state: 'POPULATED', ...dashboard, sessionId: 'x' },
  ]) {
    assert.deepEqual(observationToDocument(observation, { clock }), { ok: false, reason: 'FORBIDDEN_FIELD' });
  }
  assert.deepEqual(observationToDocument({ state: 'POPULATED', ...dashboard, extra: true }, { clock }),
    { ok: false, reason: 'UNKNOWN_KEY' });
  assert.equal(observationToDocument({ state: 'UNAVAILABLE', dateLabel: 'Tue Dec 8' }, { clock }).reason,
    'UNEXPECTED_FIELD');
  assert.equal(observationToDocument({ state: 'UNKNOWN' }, { clock }).reason, 'BAD_STATE');
  assert.equal(observationToDocument({ state: 'EMPTY', dateLabel: 'Tue Dec 8',
    sessions: dashboard.sessions }, { clock }).reason, 'EMPTY_WITH_SESSIONS');
  assert.equal(observationToDocument({ state: 'POPULATED', dateLabel: 'Tue Dec 8', sessions: [] },
    { clock }).reason, 'POPULATED_WITHOUT_SESSIONS');
  assert.equal(observationToDocument({ state: 'POPULATED', ...dashboard, empty: true },
    { clock }).reason, 'UNEXPECTED_FIELD');
  assert.equal(observationToDocument({ state: 'POPULATED', ...dashboard,
    observedAt: '2099-01-01T00:00:00.000Z' }, { clock }).reason, 'FUTURE');
  assert.equal(observationToDocument({ state: 'UNAVAILABLE' }, { clock: 'bad' }).reason, 'BAD_CLOCK');
});

test('session rows reject nested credential fields and extras, and output is normalized', () => {
  for (const [row, reason] of [
    [{ ...dashboard.sessions[0], cookies: 'secret' }, 'FORBIDDEN_FIELD'],
    [{ ...dashboard.sessions[0], token: 'secret' }, 'FORBIDDEN_FIELD'],
    [{ ...dashboard.sessions[0], note: 'extra' }, 'UNKNOWN_KEY'],
    ['not an object', 'INVALID_SESSION'],
  ]) {
    const result = observationToDocument({
      state: 'POPULATED', dateLabel: 'Tue Dec 8', sessions: [row],
    }, { clock });
    assert.deepEqual(result, { ok: false, reason });
  }
  const observed = observationToDocument({
    state: 'POPULATED', dateLabel: 'Tue Dec 8',
    sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: ' F12 ',
      availability: 'OPEN', spotsRemaining: 7 }],
  }, { clock });
  assert.equal(observed.ok, true);
  assert.deepEqual(Object.keys(observed.document),
    ['version', 'state', 'observedAt', 'dashboard']);
  assert.deepEqual(observed.document.dashboard.sessions, [{
    title: 'Math Help', teacher: 'Grace Example', room: 'F12',
    availability: 'OPEN', spotsRemaining: 7,
  }]);
});

test('injected read-only provider fails closed and never invents data', () => {
  const mock = createMockPortalProvider([
    { state: 'POPULATED', ...dashboard, sessions: structuredClone(syntheticFixtures['2026-12-08'].raw.sessions) },
    { state: 'UNAUTHENTICATED' },
  ]);
  const first = readProviderObservation({ read: mock.read, clock });
  assert.equal(first.ok, true);
  assert.equal(first.document.dashboard.sessions.length, 6);
  const second = readProviderObservation({ read: mock.read, clock });
  assert.equal(second.ok, true);
  assert.equal(second.document.state, 'AUTHENTICATION_REQUIRED');
  const exhausted = readProviderObservation({ read: mock.read, clock });
  assert.equal(exhausted.ok, true);
  assert.equal(exhausted.document.state, 'PROVIDER_UNAVAILABLE');
  assert.equal(readProviderObservation({ read: () => { throw new Error('offline'); }, clock }).reason,
    'PROVIDER_ERROR');
  assert.equal(readProviderObservation({ clock }).reason, 'NO_PROVIDER');
});
