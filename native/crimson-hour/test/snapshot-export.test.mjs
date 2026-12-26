import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import test from 'node:test';
import { exportSnapshot } from '../snapshot-export.mjs';

const tool = new URL('../snapshot-export.mjs', import.meta.url).pathname;
const clock = '2026-12-08T15:01:00.000Z';
const dashboard = {
  dateLabel: 'Tue Dec 8',
  sessions: [
    { title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 7 },
  ],
};

test('manual dashboard representation becomes a validated version 1 snapshot', () => {
  const result = exportSnapshot({
    observedAt: '2026-12-08T15:00:00.000Z', dashboard,
  }, { clock });
  assert.equal(result.ok, true);
  const document = JSON.parse(result.text);
  assert.equal(document.version, 1);
  assert.equal(document.state, 'DASHBOARD');
  assert.equal(document.dashboard.sessions.length, 1);
});

test('observation time defaults to the host clock for a manual capture', () => {
  const result = exportSnapshot({ dashboard }, { clock });
  assert.equal(result.ok, true);
  assert.equal(JSON.parse(result.text).observedAt, clock);
});

test('unknown keys, malformed rows and future observations are refused', () => {
  assert.equal(exportSnapshot({ dashboard, clock }, { clock }).reason, 'UNKNOWN_KEY');
  assert.equal(exportSnapshot({ dashboard: { dateLabel: 'Tue Dec 8', sessions: [{ title: 'x' }] } }, { clock }).ok, false);
  assert.equal(exportSnapshot({ observedAt: '2099-01-01T00:00:00.000Z', dashboard }, { clock }).reason, 'FUTURE');
  assert.equal(exportSnapshot({ dashboard: { dateLabel: 'Tue Dec 8', sessions: [] } }, { clock }).reason, 'UNCONFIRMED_EMPTY');
});

test('session extras and mismatched weekday labels are refused at capture', () => {
  const extra = {
    dashboard: {
      dateLabel: 'Tue Dec 8',
      sessions: [{ ...dashboard.sessions[0], note: 'should not persist', cookies: 'x' }],
    },
  };
  assert.equal(exportSnapshot(extra, { clock }).reason, 'UNKNOWN_KEY');
  const wrongWeekday = { dashboard: { dateLabel: 'Wed Dec 8', sessions: dashboard.sessions } };
  assert.equal(exportSnapshot(wrongWeekday, { clock }).reason, 'BAD_DATE_LABEL');
});

test('unauthenticated and unavailable exports carry an observation time', () => {
  for (const [inputState, outputState] of [
    ['AUTHENTICATION_REQUIRED', 'AUTHENTICATION_REQUIRED'],
    ['PROVIDER_UNAVAILABLE', 'PROVIDER_UNAVAILABLE'],
  ]) {
    const result = exportSnapshot({ state: inputState }, { clock });
    assert.equal(result.ok, true);
    const document = JSON.parse(result.text);
    assert.deepEqual(document, { version: 1, state: outputState, observedAt: clock });
  }
  const explicit = exportSnapshot({
    state: 'PROVIDER_UNAVAILABLE', observedAt: '2026-12-08T15:00:00.000Z',
  }, { clock });
  assert.equal(JSON.parse(explicit.text).observedAt, '2026-12-08T15:00:00.000Z');
  const future = exportSnapshot({
    state: 'PROVIDER_UNAVAILABLE', observedAt: '2099-01-01T00:00:00.000Z',
  }, { clock });
  assert.equal(future.reason, 'FUTURE');
});

test('exported document is the normalized validated shape', () => {
  const result = exportSnapshot({
    observedAt: '2026-12-08T09:00:00-06:00',
    dashboard: {
      dateLabel: 'Tue Dec 8',
      sessions: [{ title: 'Math Help', teacher: 'Grace Example', room: ' F12 ',
        availability: 'OPEN', spotsRemaining: 7 }],
    },
  }, { clock });
  assert.equal(result.ok, true);
  const document = JSON.parse(result.text);
  assert.deepEqual(Object.keys(document), ['version', 'state', 'observedAt', 'dashboard']);
  assert.equal(document.observedAt, '2026-12-08T15:00:00.000Z');
  assert.deepEqual(Object.keys(document.dashboard), ['dateLabel', 'sessions']);
  assert.deepEqual(document.dashboard.sessions, [{
    title: 'Math Help', teacher: 'Grace Example', room: 'F12', availability: 'OPEN', spotsRemaining: 7,
  }]);
});

test('CLI writes atomically with owner read mode and validates input', () => {
  const dir = mkdtempSync(join(tmpdir(), 'aegis-snapshot-export-'));
  try {
    const output = join(dir, 'snapshot.json');
    const input = JSON.stringify({ observedAt: new Date().toISOString(), dashboard });
    execFileSync(process.execPath, [tool, '--output', output], { input, encoding: 'utf8' });
    const written = JSON.parse(readFileSync(output, 'utf8'));
    assert.equal(written.version, 1);
    assert.equal(statSync(output).mode & 0o777, 0o600);
    const acl = execFileSync('/bin/ls', ['-le', output], { encoding: 'utf8' });
    // Sandboxed ls may print the Darwin compatibility UUID for UID 502.
    assert.equal(execFileSync('/usr/bin/id', ['-u', 'AEGISaegis'], { encoding: 'utf8' }).trim(), '502');
    assert.deepEqual(acl.trim().split('\n').slice(1).map(line => line.trim().replace(
      'FFFFEEEE-DDDD-CCCC-BBBB-AAAA000001F6', 'user:AEGISaegis')), ['0: user:AEGISaegis allow read']);
    assert.doesNotMatch(acl, /user:exampleuser|group:staff allow/);
    assert.equal(written.dashboard.sessions[0].room, 'F12');

    const bad = spawnSync(process.execPath, [tool, '--output', output], {
      input: JSON.stringify({ observedAt: new Date().toISOString(), dashboard, clock: 'x' }),
      encoding: 'utf8',
    });
    assert.notEqual(bad.status, 0);
    assert.match(bad.stderr, /refused:/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
