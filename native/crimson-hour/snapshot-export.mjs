#!/usr/bin/env node
// Operator-assisted snapshot capture utility for the Phase 4.0 read-only
// provider. It converts a manually supplied dashboard JSON object (or a
// complete contract document) into the versioned snapshot format, validates it
// with the same module the listener uses, and writes it atomically.
//
// This tool does not read a browser, portal, credential, cookie or Messages
// database. It reads stdin and writes one bounded JSON file. Run it as the
// writer account (UID 501) during an approved capture window.
//
// Usage:
//   node snapshot-export.mjs --stdout < dashboard.json
//   node snapshot-export.mjs [--output PATH] < dashboard.json
import { pathToFileURL } from 'node:url';
import { snapshotFromDocument, snapshotLimits } from './snapshot.mjs';
import { dashboardDate } from './sessions.mjs';
import { defaultSnapshotPath, writeAtomicFile } from './snapshot-publish.mjs';

export const defaultOutputPath = defaultSnapshotPath;
const inputLimit = 1_048_576;
const sessionKeys = ['title', 'teacher', 'room', 'availability', 'spotsRemaining'];

const reject = reason => ({ ok: false, reason });

/// Accept a complete contract document or a manual dashboard description.
/// The caller supplies the trusted host clock; the tool stamps observedAt only
/// when the manual description omits it. Existing observation times are kept
/// and validated against the clock.
export function exportSnapshot(raw, { clock = new Date().toISOString() } = {}) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return reject('NOT_AN_OBJECT');
  }
  const document = { ...raw };
  if (!('version' in document)) document.version = 1;
  if (!('state' in document)) document.state = 'DASHBOARD';
  if (document.state === 'DASHBOARD') {
    const dashboard = document.dashboard;
    if (dashboard === null || typeof dashboard !== 'object' || Array.isArray(dashboard)) {
      return reject('BAD_DASHBOARD');
    }
    if (!('observedAt' in document)) document.observedAt = clock;
    // Session rows may carry only the reviewed fields. The listener validator
    // normalizes rows, so reject extras here before any manual capture field
    // such as a note, path or token could be written into the snapshot.
    if (Array.isArray(dashboard.sessions) && dashboard.sessions.some(session =>
        session !== null && typeof session === 'object' && !Array.isArray(session) &&
        Object.keys(session).some(key => !sessionKeys.includes(key)))) {
      return reject('UNKNOWN_KEY');
    }
  } else if (!('observedAt' in document)) {
    // Phase 5: every provider state carries an observation time so an
    // unauthenticated or unavailable state also expires automatically.
    document.observedAt = clock;
  }
  const validation = snapshotFromDocument(document, clock);
  if (!validation.ok) return reject(validation.reason);
  const validated = validation.snapshot;
  // A syntactically valid label with the wrong weekday would pass schema
  // validation and then fail every lookup. Reject it during capture instead.
  if (validated.state === 'DASHBOARD' &&
      !dashboardDate(validated.raw.dateLabel, new Date(validated.observedAt))) {
    return reject('BAD_DATE_LABEL');
  }
  // Emit the validated, normalized shape only. Unknown keys are refused above
  // and validation fixes the top-level and dashboard fields.
  const outputDocument = validated.state === 'DASHBOARD'
    ? {
        version: 1,
        state: 'DASHBOARD',
        observedAt: validated.observedAt,
        dashboard: validated.raw.empty === true
          ? { dateLabel: validated.raw.dateLabel, sessions: validated.raw.sessions, empty: true }
          : { dateLabel: validated.raw.dateLabel, sessions: validated.raw.sessions },
      }
    : { version: 1, state: validated.state, observedAt: validated.observedAt };
  const output = JSON.stringify(outputDocument) + '\n';
  if (Buffer.byteLength(output, 'utf8') > snapshotLimits.maxBytes) {
    return reject('TOO_LARGE');
  }
  return { ok: true, text: output, snapshot: validation.snapshot };
}

function readStdin() {
  return new Promise((resolve, rejectPromise) => {
    const chunks = [];
    let total = 0;
    process.stdin.on('data', chunk => {
      total += chunk.length;
      if (total > inputLimit) {
        rejectPromise(new Error('INPUT_TOO_LARGE'));
        process.stdin.destroy();
        return;
      }
      chunks.push(chunk);
    });
    process.stdin.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    process.stdin.on('error', rejectPromise);
  });
}

async function main() {
  const args = process.argv.slice(2);
  let output = defaultOutputPath;
  let stdout = false;
  if (args.length === 1 && args[0] === '--stdout') {
    stdout = true;
  } else if (args.length === 0) {
    output = defaultOutputPath;
  } else if (args.length === 2 && args[0] === '--output' && args[1] !== '') {
    output = args[1];
  } else {
    process.stderr.write('Usage: snapshot-export.mjs [--output PATH | --stdout] < dashboard.json\n');
    process.exitCode = 2;
    return;
  }
  let raw;
  try {
    raw = JSON.parse(await readStdin());
  } catch {
    process.stderr.write('refused: invalid or oversized JSON input\n');
    process.exitCode = 2;
    return;
  }
  const result = exportSnapshot(raw, { clock: new Date().toISOString() });
  if (!result.ok) {
    process.stderr.write(`refused: ${result.reason}\n`);
    process.exitCode = 1;
    return;
  }
  if (stdout) {
    process.stdout.write(result.text);
    return;
  }
  try {
    writeAtomicFile(output, result.text);
  } catch {
    process.stderr.write('refused: cannot write snapshot output\n');
    process.exitCode = 1;
    return;
  }
  process.stdout.write(`CAPTURED observedAt=${result.snapshot.observedAt ?? 'n/a'}\n`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await main();
}
