#!/usr/bin/env node
// Fixed local typed lookup bridge for the offline Crimson Hour path.
// Reads one bounded JSON request on stdin and writes one JSON result on stdout.
// Fixed imports only. No shell, eval, request paths, script text or dynamic imports.
//
// Modes:
//   no argument  - synthetic fixtures only (offline console path)
//   --snapshot   - one validated snapshot document plus the listener's trusted
//                  clock, both supplied on stdin by the native reader
import { readSync } from 'node:fs';
import { validDate } from './sessions.mjs';
import { runLookup, selectPage, snapshotForDate } from './fixture.mjs';
import { evaluateSnapshot } from './snapshot.mjs';

const fixtureInputLimit = 16_384;
const snapshotInputLimit = 524_288;
const maxFilterBytes = 1_024;
const maxTitleTerms = 6;
const snapshotMode = process.argv.length === 3 && process.argv[2] === '--snapshot';
const inputLimit = snapshotMode ? snapshotInputLimit : fixtureInputLimit;

function readInput() {
  const chunks = [];
  let total = 0;
  const buffer = Buffer.alloc(4_096);
  while (true) {
    let count;
    try {
      count = readSync(0, buffer, 0, buffer.length, null);
    } catch (error) {
      if (error && error.code === 'EAGAIN') continue;
      if (error && error.code === 'EOF') break;
      throw error;
    }
    if (count === 0) break;
    total += count;
    if (total > inputLimit) return null;
    chunks.push(Buffer.from(buffer.subarray(0, count)));
  }
  return Buffer.concat(chunks).toString('utf8');
}

const safeFilter = value => typeof value === 'string' && value.trim() !== '' &&
  Buffer.byteLength(value, 'utf8') <= maxFilterBytes &&
  !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(value) &&
  !value.includes('<|') && !value.includes('|>');

const requestKeys = ['date', 'teacher', 'title', 'titleAny', 'page'];
const snapshotRequestKeys = [...requestKeys, 'clock', 'snapshot'];

function validateRequest(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const allowed = snapshotMode ? snapshotRequestKeys : requestKeys;
  if (Object.keys(value).some(key => !allowed.includes(key))) return null;
  if (typeof value.date !== 'string' || !validDate(value.date)) return null;
  const request = { date: value.date };
  for (const key of ['teacher', 'title']) {
    if (value[key] === undefined) continue;
    if (!safeFilter(value[key])) return null;
    request[key] = value[key];
  }
  if (value.titleAny !== undefined) {
    if (request.title !== undefined) return null;
    if (!Array.isArray(value.titleAny) || value.titleAny.length === 0 ||
        value.titleAny.length > maxTitleTerms) return null;
    let bytes = 0;
    for (const term of value.titleAny) {
      if (!safeFilter(term)) return null;
      bytes += Buffer.byteLength(term, 'utf8');
    }
    if (bytes > maxFilterBytes) return null;
    request.titleAny = [...value.titleAny];
  }
  let page = 1;
  if (value.page !== undefined) {
    if (!Number.isInteger(value.page) || value.page < 1 || value.page > 999) return null;
    page = value.page;
  }
  if (snapshotMode) {
    // The trusted clock and the snapshot document are both required. The
    // document may only be data; it never supplies paths, code or a clock.
    if (typeof value.clock !== 'string' || value.clock === '') return null;
    if (!value.snapshot || typeof value.snapshot !== 'object' ||
        Array.isArray(value.snapshot)) return null;
    return { request, page, clock: value.clock, snapshot: value.snapshot };
  }
  return { request, page };
}

function emit(payload, exitCode = 0) {
  process.stdout.write(JSON.stringify(payload) + '\n');
  process.exitCode = exitCode;
}

function main() {
  if (process.argv.length > 2 && !snapshotMode) {
    return emit({ ok: false, error: 'INVALID_REQUEST' }, 2);
  }
  const text = readInput();
  if (text === null) return emit({ ok: false, error: 'INVALID_REQUEST' }, 2);
  let raw;
  try {
    raw = JSON.parse(text);
  } catch {
    return emit({ ok: false, error: 'INVALID_REQUEST' }, 2);
  }
  const validated = validateRequest(raw);
  if (!validated) return emit({ ok: false, error: 'INVALID_REQUEST' }, 2);
  try {
    const result = snapshotMode
      ? evaluateSnapshot(validated.snapshot, {
        clock: validated.clock, request: validated.request,
      })
      : runLookup(snapshotForDate(validated.request.date), validated.request);
    return emit({ ok: true, result: selectPage(result, validated.page) });
  } catch {
    return emit({
      ok: true,
      result: {
        kind: 'PROVIDER_UNAVAILABLE', displayedDate: null, observedAt: null,
        sessions: [], total: 0, page: 1, totalPages: 0,
      },
    });
  }
}

main();
