import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRefreshScheduler } from '../scheduler.mjs';
import { createMockPortalProvider } from '../provider.mjs';
import { lifecyclePolicy, snapshotFromDocument } from '../snapshot.mjs';

const start = '2026-12-08T15:01:00.000Z';
const dashboard = {
  dateLabel: 'Tue Dec 8',
  sessions: [
    { title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 7 },
  ],
};

function published() {
  const items = [];
  return {
    items,
    publish(document, text) {
      items.push({ document, text });
    },
  };
}

test('a due refresh validates, publishes and schedules the next interval', () => {
  let reads = 0;
  const mock = createMockPortalProvider([
    { state: 'POPULATED', observedAt: start, ...dashboard },
  ]);
  const sink = published();
  let clock = start;
  const scheduler = createRefreshScheduler({
    read: () => { reads += 1; return mock.read(); },
    publish: sink.publish,
    now: () => clock,
  });
  assert.equal(scheduler.nextDueAt(), Date.parse(start));
  const first = scheduler.tick();
  assert.equal(first.ok, true);
  assert.equal(first.action, 'published');
  assert.equal(sink.items.length, 1);
  assert.equal(sink.items[0].document.state, 'DASHBOARD');
  assert.equal(sink.items[0].document.observedAt, start);
  assert.deepEqual(Object.keys(sink.items[0].document),
    ['version', 'state', 'observedAt', 'dashboard']);
  assert.equal(snapshotFromDocument(sink.items[0].document, start).ok, true);
  assert.equal(first.status.status, 'CURRENT');
  assert.equal(first.nextDueAt, Date.parse(start) + lifecyclePolicy.refreshIntervalMs);

  clock = '2026-12-08T15:01:30.000Z';
  const early = scheduler.tick();
  assert.equal(early.action, 'not_due');
  assert.equal(reads, 1);
  assert.equal(sink.items.length, 1);

  clock = '2026-12-08T15:02:00.000Z';
  const second = scheduler.tick();
  assert.equal(second.action, 'published');
  assert.equal(reads, 2);
  // Exhausted mock provider reports unavailable and still publishes a dated state.
  const third = scheduler.tick('2026-12-08T15:03:00.000Z');
  assert.equal(third.ok, true);
  assert.equal(sink.items[2].document.state, 'PROVIDER_UNAVAILABLE');
  assert.equal(sink.items[2].document.observedAt, '2026-12-08T15:03:00.000Z');
});

test('provider states publish with observation times and stale data is refused', () => {
  const mock = createMockPortalProvider([
    { state: 'UNAUTHENTICATED', observedAt: start },
    { state: 'POPULATED', observedAt: '2026-12-08T14:00:00.000Z', ...dashboard },
  ]);
  const sink = published();
  const scheduler = createRefreshScheduler({
    read: mock.read, publish: sink.publish, now: () => start,
  });
  const signIn = scheduler.tick();
  assert.equal(signIn.action, 'published');
  assert.equal(sink.items[0].document.state, 'AUTHENTICATION_REQUIRED');
  assert.equal(sink.items[0].document.observedAt, start);
  // The next observation is old and must not be republished as current data.
  const stale = scheduler.tick('2026-12-08T15:02:00.000Z');
  assert.equal(stale.ok, false);
  assert.equal(stale.action, 'failure');
  assert.equal(stale.reason, 'STALE_OBSERVATION');
  assert.equal(sink.items.length, 1);
  assert.equal(stale.state.failureCount, 1);
});

test('failures back off exponentially and cap at the policy maximum', () => {
  const policy = { ...lifecyclePolicy };
  let clock = Date.parse(start);
  const scheduler = createRefreshScheduler({
    read: () => { throw new Error('offline'); },
    publish: () => {},
    policy,
    now: () => clock,
  });
  const delays = [];
  for (let attempt = 1; attempt <= 6; attempt += 1) {
    const result = scheduler.tick(clock);
    assert.equal(result.ok, false);
    assert.equal(result.reason, 'PROVIDER_ERROR');
    delays.push(result.nextDueAt - clock);
    assert.equal(result.state.failureCount, attempt);
    clock = result.nextDueAt;
  }
  assert.deepEqual(delays, [
    policy.failureBackoffBaseMs,
    policy.failureBackoffBaseMs * 2,
    policy.failureBackoffBaseMs * 4,
    policy.failureBackoffBaseMs * 8,
    policy.failureBackoffMaxMs,
    policy.failureBackoffMaxMs,
  ]);
  // Not due before the backoff deadline; no provider call is made.
  let calls = 0;
  const gated = createRefreshScheduler({
    read: () => { calls += 1; return { state: 'UNAVAILABLE', observedAt: start }; },
    publish: () => {},
    now: () => start,
  });
  const failedAt = Date.parse('2026-12-08T15:01:00.000Z');
  assert.equal(gated.tick(start).ok, true);
  assert.equal(gated.tick('2026-12-08T15:01:59.000Z').action, 'not_due');
  assert.equal(calls, 1);
  assert.equal(failedAt, Date.parse(start));
});

test('publish failure counts as a failure and keeps last-known-good stale', () => {
  const mock = createMockPortalProvider([
    { state: 'POPULATED', observedAt: start, ...dashboard },
  ]);
  let failPublish = false;
  let clock = start;
  const sink = published();
  const scheduler = createRefreshScheduler({
    read: mock.read,
    publish: (document, text) => {
      if (failPublish) throw new Error('disk full');
      sink.publish(document, text);
    },
    now: () => clock,
  });
  assert.equal(scheduler.tick().ok, true);
  assert.equal(scheduler.status().status, 'CURRENT');
  // Six minutes later the previous success is stale and the next refresh fails.
  failPublish = true;
  clock = '2026-12-08T15:07:00.000Z';
  const failed = scheduler.tick();
  assert.equal(failed.ok, false);
  assert.equal(failed.reason, 'PUBLISH_FAILED');
  assert.equal(failed.status.status, 'STALE');
  assert.equal(failed.status.observedAt, Date.parse(start));
  assert.equal(sink.items.length, 1);
  assert.equal(scheduler.status().status, 'STALE');
});

test('invalid clocks, missing callbacks and provider errors fail closed', () => {
  assert.throws(() => createRefreshScheduler({ publish: () => {} }), /NO_PROVIDER/);
  assert.throws(() => createRefreshScheduler({ read: () => ({ state: 'UNAVAILABLE' }) }), /NO_PUBLISH/);
  const scheduler = createRefreshScheduler({
    read: () => ({ state: 'UNAVAILABLE', observedAt: start }),
    publish: () => {},
    now: () => start,
  });
  assert.equal(scheduler.tick('bad-clock').reason, 'BAD_CLOCK');
  assert.deepEqual(scheduler.status(), { status: 'NONE', observedAt: null });
});
