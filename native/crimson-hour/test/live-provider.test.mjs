import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, existsSync, writeFileSync, readFileSync, rmSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout as wait } from 'node:timers/promises';
import { createMockObservationAdapter, createLiveObservationAdapter } from '../live-adapter.mjs';
import { createLiveRefresher } from '../live-provider.mjs';
import { createRefreshScheduler } from '../scheduler.mjs';
import { lifecyclePolicy, snapshotFromDocument } from '../snapshot.mjs';
import { writeAtomicFile } from '../snapshot-publish.mjs';

const base = Date.parse('2026-12-08T15:01:00Z');
const dateLabel = 'Tue Dec 8';
const row = { title: 'Math', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 7 };
const dashboard = raw => ({ result: 'dashboard', raw });
const full = dashboard({ dateLabel, sessions: [row] });
const empty = dashboard({ dateLabel, sessions: [], empty: true });
const mock = (captures, now = () => base) => createMockObservationAdapter({ captures, now: () => new Date(now()) });
function setup(t, adapter, now = () => base) {
  const dir = mkdtempSync(join(tmpdir(), 'crimson-test-'));
  const file = name => join(dir, name);
  const snapshotPath = file('snapshot.json');
  const options = { enabled: true, adapter, now, snapshotPath };
  const helper = createLiveRefresher(options);
  t.after(async () => {
    await helper.stop();
    rmSync(dir, { recursive: true, force: true });
  });
  const enable = () => writeFileSync(file('refresher.enabled'), '', { mode: 0o600 });
  return { helper, file, options, enable, snapshotPath };
}

test('populated and confirmed empty publish bounded snapshots and status, then login backs off', async t => {
  let clock = base;
  const now = () => clock;
  const { helper, enable, file, snapshotPath } = setup(t, mock([full, empty, { result: 'login' }], now), now);
  enable();
  helper.start({ manual: true });
  const load = path => JSON.parse(readFileSync(path, 'utf8'));
  for (const count of [1, 0]) {
    assert.equal((await helper.tick()).action, 'published');
    const doc = load(snapshotPath);
    assert.equal(snapshotFromDocument(doc, new Date(clock).toISOString()).ok, true);
    assert.equal(doc.dashboard.sessions.length, count);
    assert.equal((await helper.tick()).action, 'not_due');
    clock += lifecyclePolicy.refreshIntervalMs;
  }
  assert.equal((await helper.tick()).reason, 'AUTHENTICATION_REQUIRED');
  assert.equal(load(snapshotPath).state, 'AUTHENTICATION_REQUIRED');
  const status = file('refresh-status.json');
  assert.equal(load(status).failureCount, 1);
  assert.equal(load(status).lastSuccessAt, new Date(clock - lifecyclePolicy.refreshIntervalMs).toISOString());
  assert.doesNotMatch(readFileSync(status, 'utf8'), /Grace|Math|sessions/);
  for (const path of [status, snapshotPath]) {
    assert.equal(statSync(path).mode & 0o777, 0o600);
    assert.equal(statSync(path).uid, 501);
  }
  assert.throws(() => writeAtomicFile(status, 'xx', { maxBytes: 1 }), /TOO_LARGE/);
  assert.throws(() => writeAtomicFile(status, 'xx', { beforeRename() { throw Error('STOP'); } }), /STOP/);
  assert.equal(load(status).failureCount, 1);
});

test('invalid, unavailable, unconfirmed, conflicting and extra data never publish a dashboard', async () => {
  for (const capture of [null, { result: 'unavailable' }, dashboard({ invalid: true }),
    dashboard({ dateLabel, sessions: [] }), dashboard({ ...full.raw, empty: true }),
    { ...full, cookie: 'secret' }, dashboard({ ...full.raw, other: true }),
    dashboard({ dateLabel, sessions: [{ ...row, token: 'secret' }] }),
    dashboard({ dateLabel, sessions: [{ ...row, spotsRemaining: 0 }] })]) {
    let doc;
    const scheduler = createRefreshScheduler({ read: mock([capture]).read, now: () => base,
      publish: value => { doc = value; } });
    assert.equal((await scheduler.tickAsync()).action, 'failure');
    assert.deepEqual(doc, { version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt: new Date(base).toISOString() });
  }
});

test('timeout aborts one capture, refuses overlap and ignores late resolution', async () => {
  let finish, signal;
  const docs = [];
  const scheduler = createRefreshScheduler({ now: () => base, publish: d => docs.push(d),
    read: s => { signal = s; return new Promise(resolve => { finish = resolve; }); } });
  const running = scheduler.tickAsync(base, { timeoutMs: 15 });
  assert.equal((await scheduler.tickAsync()).reason, 'BUSY');
  assert.equal(scheduler.tick().reason, 'BUSY');
  assert.equal((await running).reason, 'TIMEOUT');
  assert.ok(signal.aborted);
  finish({ state: 'EMPTY', dateLabel, sessions: [] });
  await wait(1);
  assert.deepEqual(docs.map(d => d.state), ['PROVIDER_UNAVAILABLE']);
});

test('stale data, capture errors and publication failures back off to cap', async () => {
  let clock = base;
  let attempt = 0;
  const scheduler = createRefreshScheduler({ now: () => clock, read: () => {
    if (++attempt === 1) return { state: 'EMPTY', dateLabel, sessions: [], observedAt: new Date(base - 86400000).toISOString() };
    throw Error('private');
  }, publish: d => {
    if (attempt === 2) throw Error('disk');
    assert.equal(d.state, 'PROVIDER_UNAVAILABLE');
  } });
  for (let i = 1; i <= 9; i++) {
    const result = await scheduler.tickAsync();
    assert.equal(result.action, 'failure');
    if (i === 1) assert.equal(result.reason, 'STALE_OBSERVATION');
    if (i === 2) assert.equal(result.reason, 'PUBLISH_FAILED');
    assert.equal(result.state.lastSuccessAt, null);
    assert.equal(result.nextDueAt - clock, Math.min(30000 * 2 ** (i - 1), 300000));
    clock = result.nextDueAt;
  }
});

test('account, opt-in, marker and exclusive lock required, kill switch cancels mid-read', async t => {
  let signal;
  const { helper, file, enable, options, snapshotPath } = setup(t,
    createLiveObservationAdapter({ capture: s => { signal = s; return new Promise(() => {}); } }));
  assert.throws(() => createLiveRefresher({ ...options, uid: 502 }), /WRONG_ACCOUNT/);
  assert.throws(() => createLiveRefresher({ ...options, enabled: false }), /NOT_ENABLED/);
  assert.throws(() => helper.start(), /KILL_SWITCH/);
  enable();
  helper.start({ manual: true });
  assert.throws(() => createLiveRefresher(options).start(), /LOCK_HELD/);
  const run = helper.tick();
  writeFileSync(file('refresher.disabled'), '');
  assert.equal((await run).action, 'cancelled');
  await helper.stop();
  assert.ok(signal.aborted);
  for (const path of [snapshotPath, snapshotPath + '.lock', file('refresh-status.json')]) assert.ok(!existsSync(path));
});

test('automatic timer starts capture and signal shutdown releases lock without publication', async t => {
  let signal;
  const { helper, enable, snapshotPath } = setup(t, { read(s) { signal = s; return new Promise(() => {}); } });
  enable();
  const original = new Set(process.listeners('SIGTERM'));
  helper.start();
  for (let i = 0; !signal && i < 100; i++) await wait(5);
  const handler = process.listeners('SIGTERM').find(fn => !original.has(fn));
  handler();
  assert.equal(helper.running, false);
  await helper.stop();
  assert.ok(signal.aborted);
  assert.ok(!existsSync(snapshotPath + '.lock'));
  assert.ok(!existsSync(snapshotPath));
  assert.ok(!process.listeners('SIGTERM').includes(handler));
});

test('a capture after tick start is valid only through the completion clock', async () => {
  for (const offset of [1, 3]) {
    let clock = base;
    let doc;
    const scheduler = createRefreshScheduler({
      now: () => clock, publish: value => { doc = value; },
      read: async () => {
        clock += 2;
        return { state: 'EMPTY', dateLabel, sessions: [], observedAt: new Date(base + offset).toISOString() };
      },
    });
    const result = await scheduler.tickAsync();
    assert.equal(result.ok, offset === 1);
    assert.equal(doc.state, offset === 1 ? 'DASHBOARD' : 'PROVIDER_UNAVAILABLE');
  }
});
