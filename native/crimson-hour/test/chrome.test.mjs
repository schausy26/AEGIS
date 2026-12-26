import assert from 'node:assert/strict';
import { test } from 'node:test';
import { PassThrough } from 'node:stream';
import { createChannel } from '../chrome-host.mjs';
import { capturePage, inspect } from '../chrome/capture.mjs';
import { createLiveObservationAdapter } from '../live-adapter.mjs';
import { createRefreshScheduler } from '../scheduler.mjs';

function frame(msg) {
  const body = Buffer.from(JSON.stringify(msg));
  const size = Buffer.alloc(4);
  size.writeUInt32LE(body.length);
  return Buffer.concat([size, body]);
}
function driver(states, raw) {
  let reads = 0;
  const readDashboard = () => {};
  return { readDashboard, wait: async () => {}, get reads() { return reads; },
    async run(fn, args, id) {
      if (fn === inspect) {
        const [documentId, result] = states.shift() ?? ['new', 'left'];
        return { documentId, result };
      }
      if (fn === readDashboard) { reads++; assert.equal(id, 'new'); return { result: raw }; }
      assert.equal(id, 'old');
      return { result: true };
    } };
}

test('unavailable portal is neither confirmed empty nor signed out', async () => {
  const d = driver([['old','unavailable'],['new','loading'],['new','unavailable']]);
  assert.deepEqual(await capturePage(d), { result: 'unavailable' });
  assert.equal(d.reads, 0);
});
test('login and navigation never yield dashboard content', async () => {
  for (const state of ['login','left']) {
    const d = driver([['old','ready'],['new',state]]);
    assert.equal((await capturePage(d)).result, state === 'login' ? 'login' : 'unavailable');
    assert.equal(d.reads, 0);
  }
});
test('fresh document through fragmented native message and scheduler', async () => {
  const d = driver([['old','ready'],['old','ready'],['new','ready']],
    { dateLabel: 'Tue Dec 8', sessions: [], empty: true });
  const input = new PassThrough(), output = new PassThrough();
  const channel = createChannel(input, output, () => {});
  const now = () => new Date('2026-12-08T15:00:00.000Z');
  const adapter = createLiveObservationAdapter({ capture: channel.capture, now });
  let doc;
  const scheduler = createRefreshScheduler({ read: adapter.read, publish: v => { doc = v; }, now: () => +now() });
  const run = scheduler.tickAsync();
  assert.deepEqual(output.read(), frame({ id: 1 }));
  const message = frame({ id: 1, capture: await capturePage(d) });
  input.write(message.subarray(0, 3));
  input.write(message.subarray(3));
  assert.equal((await run).ok, true);
  assert.equal(doc.dashboard.empty, true);
  assert.equal(d.reads, 1);
  channel.close();
});
test('oversized, unexpected or mismatched native messages close the channel', async () => {
  for (const msg of [Buffer.from([1,0,4,0]), frame({ id: 2, capture: {} }), frame({ id: 1, capture: {}, extra: true })]) {
    const input = new PassThrough();
    let closed = false;
    const channel = createChannel(input, new PassThrough(), () => { closed = true; });
    const response = channel.capture(new AbortController().signal);
    input.write(msg);
    assert.equal(await response, null);
    assert.equal(closed, true);
  }
});

test('worker reports a missing host without displaying native details or requesting a read', async t => {
  let click, disconnect, title, badge;
  const { dashboardURL } = await import('../chrome/capture.mjs');
  const port = { onDisconnect: { addListener(fn) { disconnect = fn; } }, onMessage: { addListener() {} } };
  globalThis.chrome = {
    action: {
      onClicked: { addListener(fn) { click = fn; } },
      setTitle(arg) { title = arg.title; }, setBadgeText(arg) { badge = arg.text; },
    },
    runtime: { connectNative: () => port, lastError: { message: 'Specified native messaging host not found /private/path' } },
    tabs: { onRemoved: { addListener() {}, removeListener() {} } },
  };
  t.after(() => { delete globalThis.chrome; });
  const { mkdtempSync, copyFileSync, rmSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(), 'reader-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  for (const name of ['chrome/worker.mjs','chrome/capture.mjs','dashboard.mjs','sessions.mjs']) {
    copyFileSync(new URL('../' + name, import.meta.url), join(dir, name.split('/').pop()));
  }
  await import(join(dir, 'worker.mjs'));
  click({ id: 7, url: 'about:blank' });
  assert.equal(badge, 'TAB');
  click({ id: 7, url: dashboardURL });
  disconnect();
  assert.equal(badge, 'ERR');
  assert.match(title, /registration missing/);
  assert.doesNotMatch(title, /private/);
});
