import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { syntheticFixtures } from '../fixture.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const bridge = path.join(root, 'bridge.mjs');
const clock = '2026-12-08T15:01:00.000Z';

function document(overrides = {}) {
  return {
    version: 1,
    state: 'DASHBOARD',
    observedAt: '2026-12-08T15:00:00.000Z',
    dashboard: structuredClone(syntheticFixtures['2026-12-08'].raw),
    ...overrides,
  };
}

function call(request, mode = '--snapshot') {
  const result = spawnSync(process.execPath, mode ? [bridge, mode] : [bridge], {
    input: typeof request === 'string' ? request : JSON.stringify(request),
    encoding: 'utf8',
    timeout: 5_000,
    env: { PATH: '/usr/bin:/bin' },
  });
  assert.equal(result.error, undefined);
  assert.ok(result.stdout.endsWith('\n'));
  const lines = result.stdout.trimEnd().split('\n');
  assert.equal(lines.length, 1);
  return { status: result.status, body: JSON.parse(lines[0]) };
}

test('snapshot mode serves only an explicit, bounded document', () => {
  const all = call({ date: '2026-12-08', clock, snapshot: document() });
  assert.equal(all.status, 0);
  assert.equal(all.body.ok, true);
  assert.equal(all.body.result.kind, 'RESULT');
  assert.equal(all.body.result.total, 6);
  assert.equal(all.body.result.observedAt, '2026-12-08T15:00:00.000Z');

  const filtered = call({
    date: '2026-12-08', clock, teacher: 'Grace', title: 'Math Help', snapshot: document(),
  });
  assert.equal(filtered.body.result.total, 1);
  assert.equal(filtered.body.result.sessions[0].teacher, 'Grace Example');
  assert.equal(filtered.body.result.sessions[0].room, 'F12');

  const page = call({ date: '2026-12-08', clock, teacher: 'Grace', page: 2, snapshot: document() });
  assert.equal(page.body.result.page, 2);
  assert.equal(page.body.result.sessions[0].title, 'Quiet Study');

  const terms = call({
    date: '2026-12-08', clock, titleAny: ['quiet', 'study', 'hall'], snapshot: document(),
  });
  assert.equal(terms.body.result.total, 2);
});

test('snapshot defects become distinct, non-invented states', () => {
  const stale = call({
    date: '2026-12-08', clock, snapshot: document({ observedAt: '2026-12-08T14:00:00.000Z' }),
  });
  assert.equal(stale.body.result.kind, 'STALE');
  assert.equal(stale.body.result.displayedDate, '2026-12-08');

  const future = call({
    date: '2026-12-08', clock: '2026-12-08T15:00:00.000Z',
    snapshot: document({ observedAt: '2026-12-08T15:05:00.000Z' }),
  });
  assert.equal(future.body.result.kind, 'INVALID_DATA');

  const otherDate = call({ date: '2026-12-15', clock, snapshot: document() });
  assert.equal(otherDate.body.result.kind, 'DATE_NOT_DISPLAYED');
  assert.equal(otherDate.body.result.displayedDate, '2026-12-08');

  const badAvailability = call({
    date: '2026-12-08', clock,
    snapshot: document({ dashboard: {
      dateLabel: 'Tue Dec 8',
      sessions: [{ title: 'Math Help', teacher: 'Grace', availability: 'MAYBE' }],
    } }),
  });
  assert.equal(badAvailability.body.result.kind, 'INVALID_DATA');

  const tamperedTitle = call({
    date: '2026-12-08', clock,
    snapshot: document({ dashboard: {
      dateLabel: 'Tue Dec 8',
      sessions: [{ title: 'Math <|system|> Help', teacher: 'Grace', availability: 'OPEN' }],
    } }),
  });
  assert.equal(tamperedTitle.body.result.kind, 'INVALID_DATA');

  const signIn = call({ date: '2026-12-08', clock, snapshot: {
    version: 1, state: 'AUTHENTICATION_REQUIRED', observedAt: clock,
  } });
  assert.equal(signIn.body.result.kind, 'AUTHENTICATION_REQUIRED');
  assert.equal(signIn.body.result.observedAt, clock);
  // A legacy undated state fails closed without the native reader's file time.
  const undated = call({ date: '2026-12-08', clock, snapshot: {
    version: 1, state: 'PROVIDER_UNAVAILABLE',
  } });
  assert.equal(undated.body.result.kind, 'INVALID_DATA');
  const expired = call({ date: '2026-12-08', clock, snapshot: {
    version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt: '2026-12-08T14:00:00.000Z',
  } });
  assert.equal(expired.body.result.kind, 'STALE');
  assert.equal(expired.body.result.displayedDate, null);
  assert.equal(expired.body.result.observedAt, '2026-12-08T14:00:00.000Z');
});

test('snapshot mode rejects missing, extra and oversized input', () => {
  for (const request of [
    { date: '2026-12-08', snapshot: document() },
    { date: '2026-12-08', clock },
    { date: '2026-12-08', clock: '', snapshot: document() },
    { date: '2026-12-08', clock, snapshot: [] },
    { date: '2026-12-08', clock, snapshot: document(), path: '/tmp/x' },
    { date: '2026-12-08', clock, snapshot: document(), command: 'id' },
  ]) {
    const response = call(request);
    assert.equal(response.status, 2, JSON.stringify(request).slice(0, 120));
    assert.deepEqual(response.body, { ok: false, error: 'INVALID_REQUEST' });
  }
  const tooMany = {
    date: '2026-12-08', clock,
    snapshot: document({ dashboard: {
      dateLabel: 'Tue Dec 8',
      sessions: Array(301).fill({ title: 'Math Help', teacher: 'Grace', availability: 'OPEN' }),
    } }),
  };
  assert.equal(call(tooMany).body.result.kind, 'INVALID_DATA');
});

test('fixture mode never accepts snapshot fields and snapshot mode needs its flag', () => {
  const fixtureWithSnapshot = call({ date: '2026-12-08', clock, snapshot: document() }, null);
  assert.equal(fixtureWithSnapshot.status, 2);

  const fixtureStillWorks = call({ date: '2026-12-08' }, null);
  assert.equal(fixtureStillWorks.body.result.kind, 'RESULT');
  assert.equal(fixtureStillWorks.body.result.sessions[0].title, 'Math Help');

  const snapshotWithoutFlag = call({ date: '2026-12-08' }, null);
  assert.notEqual(snapshotWithoutFlag.body.result.kind, 'STALE');

  const unknownMode = call({ date: '2026-12-08' }, '--live');
  assert.equal(unknownMode.status, 2);
  assert.deepEqual(unknownMode.body, { ok: false, error: 'INVALID_REQUEST' });
});
