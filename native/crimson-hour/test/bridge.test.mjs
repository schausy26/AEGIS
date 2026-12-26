import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const bridge = path.join(root, 'bridge.mjs');

function call(request) {
  const result = spawnSync(process.execPath, [bridge], {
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

test('bridge returns typed rows for exact request shapes', () => {
  const all = call({ date: '2026-12-08' });
  assert.equal(all.status, 0);
  assert.equal(all.body.ok, true);
  assert.equal(all.body.result.kind, 'RESULT');
  assert.equal(all.body.result.total, 6);
  assert.equal(all.body.result.page, 1);
  assert.equal(all.body.result.sessions[0].title, 'Math Help');
  assert.equal(all.body.result.sessions[0].room, 'F12');
  assert.equal(all.body.result.observedAt, '2026-12-08T15:00:00.000Z');

  const combined = call({
    date: '2026-12-08', teacher: 'Grace', title: 'Math Help',
  });
  assert.equal(combined.body.result.total, 1);
  assert.equal(combined.body.result.sessions[0].teacher, 'Grace Example');

  const pageTwo = call({ date: '2026-12-08', teacher: 'grace', page: 2 });
  assert.equal(pageTwo.body.result.page, 2);
  assert.equal(pageTwo.body.result.total, 2);
  assert.equal(pageTwo.body.result.sessions[0].title, 'Quiet Study');
  assert.equal(pageTwo.body.result.sessions[0].room, null);

  const other = call({ date: '2026-12-09' });
  assert.equal(other.body.result.displayedDate, '2026-12-09');
  assert.equal(other.body.result.sessions[0].title, 'Science Lab');

  const empty = call({ date: '2026-12-11' });
  assert.equal(empty.body.result.kind, 'NO_SESSIONS');

  const unobserved = call({ date: '2026-12-15' });
  assert.equal(unobserved.body.result.kind, 'DATE_NOT_DISPLAYED');
  assert.equal(unobserved.body.result.displayedDate, '2026-12-08');
  assert.equal(unobserved.body.result.observedAt, '2026-12-08T15:00:00.000Z');

  const out = call({ date: '2026-12-08', teacher: 'Grace', page: 3 });
  assert.equal(out.body.result.kind, 'PAGE_OUT_OF_RANGE');
  assert.equal(out.body.result.total, 2);

  const terms = call({ date: '2026-12-08', titleAny: ['quiet', 'study', 'hall'] });
  assert.equal(terms.body.result.kind, 'RESULT');
  assert.equal(terms.body.result.total, 2);
  assert.equal(terms.body.result.sessions[0].title, 'Quiet Study');
  const termsPage = call({ date: '2026-12-08', titleAny: ['quiet', 'study', 'hall'], page: 2 });
  assert.equal(termsPage.body.result.sessions[0].title, 'Study Hall');
  const termsNone = call({ date: '2026-12-08', titleAny: ['astronomy'] });
  assert.equal(termsNone.body.result.kind, 'NO_MATCH');
  const stale = call({ date: '2026-12-12' });
  assert.equal(stale.body.result.kind, 'STALE');
  assert.equal(stale.body.result.sessions.length, 0);

  // Partial substrings inside words must not match titles or teachers.
  const partialTitle = call({ date: '2026-12-08', title: 'ath' });
  assert.equal(partialTitle.body.result.kind, 'NO_MATCH');
  const partialTeacher = call({ date: '2026-12-08', teacher: 'ace' });
  assert.equal(partialTeacher.body.result.kind, 'NO_MATCH');
  const wordTitle = call({ date: '2026-12-08', title: 'math' });
  assert.equal(wordTitle.body.result.total, 2);
  const wordTeacher = call({ date: '2026-12-08', teacher: 'grace' });
  assert.equal(wordTeacher.body.result.total, 2);
});

test('bridge rejects malformed and unknown requests', () => {
  for (const request of [
    '{',
    'null',
    '[]',
    {},
    { date: '2026-13-40' },
    { date: '2026-12-08', teacher: '' },
    { date: '2026-12-08', teacher: '   ' },
    { date: '2026-12-08', room: 'F12' },
    { date: '2026-12-08', page: 0 },
    { date: '2026-12-08', page: '1' },
    { date: '2026-12-08', title: 'bad\nline' },
    { date: '2026-12-08', title: 'reserved <|role|>' },
    { date: '2026-12-08', title: 'x'.repeat(1_025) },
    { date: '2026-12-08', titleAny: [] },
    { date: '2026-12-08', titleAny: ['ok', ''] },
    { date: '2026-12-08', titleAny: ['a', 'b', 'c', 'd', 'e', 'f', 'g'] },
    { date: '2026-12-08', title: 'Math', titleAny: ['Math'] },
    { date: '2026-12-08', titleAny: 'Math' },
  ]) {
    const response = call(request);
    assert.equal(response.status, 2, JSON.stringify(request));
    assert.deepEqual(response.body, { ok: false, error: 'INVALID_REQUEST' });
  }
});

test('bridge rejects input beyond the bound without hanging', () => {
  const response = call('{"date":"2026-12-08","title":"' + 'a'.repeat(20_000) + '"}');
  assert.equal(response.status, 2);
  assert.deepEqual(response.body, { ok: false, error: 'INVALID_REQUEST' });
});
