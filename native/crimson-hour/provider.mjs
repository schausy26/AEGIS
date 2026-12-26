// Read-only Crimson Hub provider boundary for the Phase 5 service. This module
// converts a bounded portal observation into a validated snapshot document.
// It performs no network request and never reads browser state, cookies,
// credentials, headers, passwords or MFA secrets. A future live adapter must
// supply an operator-authenticated observation through the injected `read`
// callback; this module rejects credential-shaped fields and stale observations
// before publication.
import { snapshotFromDocument } from './snapshot.mjs';

export const providerObservationStates = Object.freeze([
  'UNAUTHENTICATED', 'UNAVAILABLE', 'STALE', 'EMPTY', 'POPULATED',
]);

const observationKeys = ['state', 'observedAt', 'dateLabel', 'sessions', 'empty'];
const sessionKeys = ['title', 'teacher', 'room', 'availability', 'spotsRemaining'];
const forbiddenParts = [
  'cookie', 'authorization', 'header', 'password', 'token', 'credential',
  'secret', 'mfa', 'session', 'profile', 'url', 'path',
];

const reject = reason => ({ ok: false, reason });

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function validate(document, clock) {
  const validation = snapshotFromDocument(document, clock);
  if (!validation.ok) return reject(validation.reason);
  const snapshot = validation.snapshot;
  // Emit only the validated normalized shape. No unvalidated extra field from
  // an observation can reach a published snapshot.
  const normalized = snapshot.state === 'DASHBOARD'
    ? {
        version: 1,
        state: 'DASHBOARD',
        observedAt: snapshot.observedAt,
        dashboard: snapshot.raw.empty === true
          ? { dateLabel: snapshot.raw.dateLabel, sessions: snapshot.raw.sessions, empty: true }
          : { dateLabel: snapshot.raw.dateLabel, sessions: snapshot.raw.sessions },
      }
    : { version: 1, state: snapshot.state, observedAt: snapshot.observedAt };
  return { ok: true, document: normalized, snapshot };
}

function rejectSessionExtras(sessions) {
  for (const session of sessions) {
    if (!isPlainObject(session)) return 'INVALID_SESSION';
    for (const key of Object.keys(session)) {
      if (sessionKeys.includes(key)) continue;
      const lower = key.toLowerCase();
      if (forbiddenParts.some(part => lower.includes(part))) return 'FORBIDDEN_FIELD';
      return 'UNKNOWN_KEY';
    }
  }
  return null;
}

/// Convert one provider observation to a snapshot document and validate it
/// with the same contract the listener uses. The output always carries an
/// explicit observation time, including unauthenticated and unavailable states.
/// A stale provider observation is refused so a cached view cannot be
/// republished as current.
export function observationToDocument(observation, { clock } = {}) {
  if (!isPlainObject(observation)) return reject('NOT_AN_OBJECT');
  if (typeof clock !== 'string') return reject('BAD_CLOCK');
  for (const key of Object.keys(observation)) {
    if (observationKeys.includes(key)) continue;
    const lower = key.toLowerCase();
    if (forbiddenParts.some(part => lower.includes(part))) return reject('FORBIDDEN_FIELD');
    return reject('UNKNOWN_KEY');
  }
  if (!providerObservationStates.includes(observation.state)) return reject('BAD_STATE');
  if (observation.state === 'STALE') return reject('STALE_OBSERVATION');
  const observedAt = observation.observedAt ?? clock;
  if (observation.state === 'UNAUTHENTICATED') {
    if ('dateLabel' in observation || 'sessions' in observation || 'empty' in observation) {
      return reject('UNEXPECTED_FIELD');
    }
    return validate({ version: 1, state: 'AUTHENTICATION_REQUIRED', observedAt }, clock);
  }
  if (observation.state === 'UNAVAILABLE') {
    if ('dateLabel' in observation || 'sessions' in observation || 'empty' in observation) {
      return reject('UNEXPECTED_FIELD');
    }
    return validate({ version: 1, state: 'PROVIDER_UNAVAILABLE', observedAt }, clock);
  }
  if (typeof observation.dateLabel !== 'string' || !Array.isArray(observation.sessions)) {
    return reject('BAD_DASHBOARD');
  }
  const sessionDefect = rejectSessionExtras(observation.sessions);
  if (sessionDefect !== null) return reject(sessionDefect);
  if (observation.state === 'EMPTY') {
    if (observation.sessions.length !== 0) return reject('EMPTY_WITH_SESSIONS');
    if ('empty' in observation && observation.empty !== true) return reject('BAD_DASHBOARD');
  } else {
    if (observation.sessions.length === 0) return reject('POPULATED_WITHOUT_SESSIONS');
    if ('empty' in observation) return reject('UNEXPECTED_FIELD');
  }
  const dashboard = observation.state === 'EMPTY'
    ? { dateLabel: observation.dateLabel, sessions: [], empty: true }
    : { dateLabel: observation.dateLabel, sessions: observation.sessions };
  return validate({
    version: 1, state: 'DASHBOARD', observedAt, dashboard,
  }, clock);
}

/// Read one observation from an injected read-only provider. The callback is
/// the only place a future live authenticated adapter can plug in. Failure is
/// reported as provider unavailable and never invents a dashboard.
export function readProviderObservation({ read, clock } = {}) {
  if (typeof read !== 'function') return reject('NO_PROVIDER');
  let observation;
  try {
    observation = read();
  } catch {
    return reject('PROVIDER_ERROR');
  }
  return observationToDocument(observation, { clock });
}

/// Offline mock provider for development and tests. No network, browser or
/// credential access is performed. It serves one observation per call and
/// reports exhaustion as unavailable.
export function createMockPortalProvider(observations) {
  if (!Array.isArray(observations) || observations.length === 0) {
    throw new Error('INVALID_FIXTURE');
  }
  let index = 0;
  return Object.freeze({
    kind: 'offline-fixture',
    read() {
      if (index >= observations.length) return { state: 'UNAVAILABLE' };
      const next = observations[index];
      index += 1;
      return structuredClone(next);
    },
  });
}

/// Async bounded observation read. The callback gets an abort signal. A hard
/// timeout and external cancellation always settle the read as a fixed result.
export async function readProviderObservationAsync({ read, clock, timeoutMs = 5000, signal } = {}) {
  if (typeof read !== 'function') return reject('NO_PROVIDER');
  if (typeof clock !== 'string') return reject('BAD_CLOCK');
  if (typeof timeoutMs !== 'number' || !Number.isFinite(timeoutMs) || timeoutMs <= 0 || timeoutMs > 30000) {
    return reject('BAD_TIMEOUT');
  }
  if (signal !== undefined && (signal === null || typeof signal.aborted !== 'boolean' ||
      typeof signal.addEventListener !== 'function')) return reject('BAD_SIGNAL');
  if (signal?.aborted) return reject('CANCELLED');
  const controller = new AbortController();
  let timer;
  let onAbort;
  const guard = new Promise(resolve => {
    timer = setTimeout(() => {
      controller.abort();
      resolve(reject('TIMEOUT'));
    }, timeoutMs);
    if (signal) {
      onAbort = () => {
        controller.abort();
        resolve(reject('CANCELLED'));
      };
      signal.addEventListener('abort', onAbort, { once: true });
    }
  });
  const work = (async () => {
    let observation;
    try {
      observation = await read(controller.signal);
    } catch {
      return reject('PROVIDER_ERROR');
    }
    if (controller.signal.aborted) return reject(signal?.aborted ? 'CANCELLED' : 'TIMEOUT');
    try { return observationToDocument(observation, { clock }); }
    catch { return reject('PROVIDER_ERROR'); }
  })();
  const result = await Promise.race([work, guard]);
  clearTimeout(timer);
  if (signal && onAbort) signal.removeEventListener('abort', onAbort);
  return result;
}
