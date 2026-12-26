// Bounded, versioned snapshot contract for the Phase 4.0 read-only provider.
// The snapshot file is written by a supervised capture or provider step under
// the Crimson Hub account, then read once by the listener account. This module
// treats all snapshot content as untrusted data: it checks the schema,
// normalizes rows with the same code as the fixture path and never trusts a
// clock or date supplied by the file. Freshness uses the listener's trusted
// clock only.
import { normalizeSessions, parseTimestamp, runLookup, staleAfterMs, futureSkewMs } from './fixture.mjs';
import { dateLabel } from './sessions.mjs';

export const snapshotVersion = 1;

export const snapshotLimits = Object.freeze({
  // Raw file bound, enforced before parse by the native reader as well.
  maxBytes: 262_144,
  maxSessions: 300,
});

// Phase 5 lifecycle policy. All values are milliseconds. A refresh scheduler
// uses the interval and capped exponential backoff. A failed or stale
// observation is never returned as current data.
export const lifecyclePolicy = Object.freeze({
  dashboardStaleAfterMs: staleAfterMs,
  stateStaleAfterMs: 5 * 60 * 1000,
  refreshIntervalMs: 60 * 1000,
  failureBackoffBaseMs: 30 * 1000,
  failureBackoffMaxMs: 5 * 60 * 1000,
});

const states = ['DASHBOARD', 'AUTHENTICATION_REQUIRED', 'PROVIDER_UNAVAILABLE'];
const topLevelKeys = ['version', 'state', 'observedAt', 'dashboard'];
const dashboardKeys = ['dateLabel', 'sessions', 'empty'];
const timestampMaxLength = 40;
const labelMaxLength = 40;

const reject = reason => ({ ok: false, reason });

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function hasUnknownKey(value, allowed) {
  return Object.keys(value).some(key => !allowed.includes(key));
}

function toMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  return parseTimestamp(value).getTime();
}

export function emptyResult(kind, displayedDate = null, observedAt = null) {
  return { kind, displayedDate, observedAt, sessions: [], total: 0, page: 1, totalPages: 0 };
}

/// Validate one parsed snapshot document against the trusted listener clock.
/// Returns `{ ok: true, snapshot }` for `runLookup`, or a fixed reason.
/// All states may carry `observedAt`. A legacy undated non-dashboard document
/// is still accepted for backward compatibility and is marked `undated: true`;
/// the native reader substitutes the checked file modification time so the
/// state expires automatically.
export function snapshotFromDocument(document, clock) {
  let clockDate;
  try {
    clockDate = parseTimestamp(clock);
  } catch {
    return reject('BAD_CLOCK');
  }
  if (!isPlainObject(document)) return reject('NOT_AN_OBJECT');
  if (hasUnknownKey(document, topLevelKeys)) return reject('UNKNOWN_KEY');
  if (document.version !== snapshotVersion) return reject('BAD_VERSION');
  if (typeof document.state !== 'string' || !states.includes(document.state)) {
    return reject('BAD_STATE');
  }
  if (document.state !== 'DASHBOARD') {
    if ('dashboard' in document) return reject('UNEXPECTED_FIELD');
    if ('observedAt' in document) {
      if (typeof document.observedAt !== 'string' ||
          document.observedAt.length > timestampMaxLength) return reject('BAD_TIMESTAMP');
      let observed;
      try {
        observed = parseTimestamp(document.observedAt);
      } catch {
        return reject('BAD_TIMESTAMP');
      }
      if (observed.getTime() > clockDate.getTime() + futureSkewMs) return reject('FUTURE');
      return {
        ok: true,
        snapshot: {
          state: document.state,
          observedAt: observed.toISOString(),
          clock: clockDate.toISOString(),
          undated: false,
        },
      };
    }
    return { ok: true, snapshot: { state: document.state, undated: true } };
  }
  if (!('observedAt' in document) || !('dashboard' in document)) return reject('MISSING_FIELD');

  let observed;
  try {
    observed = parseTimestamp(document.observedAt);
  } catch {
    return reject('BAD_TIMESTAMP');
  }
  if (typeof document.observedAt !== 'string' ||
      document.observedAt.length > timestampMaxLength) {
    return reject('BAD_TIMESTAMP');
  }

  const raw = document.dashboard;
  if (!isPlainObject(raw)) return reject('BAD_DASHBOARD');
  if (hasUnknownKey(raw, dashboardKeys)) return reject('BAD_DASHBOARD');
  if (typeof raw.dateLabel !== 'string' || raw.dateLabel.length > labelMaxLength ||
      !dateLabel.test(raw.dateLabel)) {
    return reject('BAD_DATE_LABEL');
  }
  if ('empty' in raw && raw.empty !== true) return reject('BAD_DASHBOARD');
  if (!Array.isArray(raw.sessions)) return reject('BAD_SESSIONS');
  if (raw.sessions.length > snapshotLimits.maxSessions) return reject('TOO_MANY_SESSIONS');

  let sessions;
  try {
    sessions = normalizeSessions(raw.sessions);
  } catch (error) {
    return reject(error && typeof error.message === 'string' ? error.message : 'BAD_SESSION');
  }
  // An empty list must be an explicitly confirmed empty date.
  if (sessions.length === 0 && raw.empty !== true) return reject('UNCONFIRMED_EMPTY');
  // An observation ahead of the listener's trusted clock is not believable.
  if (observed.getTime() > clockDate.getTime() + futureSkewMs) return reject('FUTURE');

  return {
    ok: true,
    snapshot: {
      state: 'DASHBOARD',
      raw: raw.empty === true
        ? { dateLabel: raw.dateLabel, sessions, empty: true }
        : { dateLabel: raw.dateLabel, sessions },
      observedAt: observed.toISOString(),
      clock: clockDate.toISOString(),
    },
  };
}

/// Validate the document, then run the reused deterministic lookup. All
/// snapshot defects fail closed to the existing `INVALID_DATA` state so the
/// reply never invents availability or a requested date. A dated
/// authentication/unavailable state expires like a dashboard observation and
/// then returns `STALE` with its observation time, never as current state.
export function evaluateSnapshot(document, { clock, request = {} } = {}) {
  if (!isPlainObject(request)) return emptyResult('INVALID_DATA');
  const validation = snapshotFromDocument(document, clock);
  if (!validation.ok) return emptyResult('INVALID_DATA');
  const snapshot = validation.snapshot;
  if (snapshot.state !== 'DASHBOARD') {
    // A legacy undated state has no trustworthy time in JavaScript. The native
    // reader substitutes the checked file modification time before lookup;
    // direct callers fail closed instead of returning it as current forever.
    if (snapshot.undated) return emptyResult('INVALID_DATA');
    const age = parseTimestamp(clock).getTime() - parseTimestamp(snapshot.observedAt).getTime();
    if (age > lifecyclePolicy.stateStaleAfterMs) {
      return emptyResult('STALE', null, snapshot.observedAt);
    }
    return { ...emptyResult(snapshot.state), observedAt: snapshot.observedAt };
  }
  return runLookup(snapshot, request);
}

/// True when the listener's trusted clock is inside the freshness window.
export function isFresh(observedAt, clock, maxAgeMs = staleAfterMs) {
  try {
    return parseTimestamp(clock).getTime() - parseTimestamp(observedAt).getTime() <= maxAgeMs;
  } catch {
    return false;
  }
}

// MARK: Refresh lifecycle

/// Capped exponential backoff for consecutive provider failures. Attempt 0
/// has no delay; attempt 1 uses the base delay; later attempts double until
/// the policy maximum.
export function backoffDelayMs(failures, policy = lifecyclePolicy) {
  const attempt = Number.isInteger(failures) && failures > 0 ? failures : 0;
  if (attempt === 0) return 0;
  return Math.min(policy.failureBackoffMaxMs,
    policy.failureBackoffBaseMs * (2 ** Math.min(attempt - 1, 20)));
}

/// Pure scheduler state. The caller owns timers and persistence; this module
/// only computes due times, backoff and last-known-good status offline.
export function createRefreshState(now) {
  const at = toMs(now);
  return {
    lastAttemptAt: null,
    lastSuccessAt: null,
    lastObservedAt: null,
    failureCount: 0,
    nextDueAt: at,
  };
}

export function isRefreshDue(state, now) {
  return toMs(now) >= state.nextDueAt;
}

export function recordRefreshSuccess(state, { now, observedAt }, policy = lifecyclePolicy) {
  const at = toMs(now);
  const observed = toMs(observedAt);
  return {
    lastAttemptAt: at,
    lastSuccessAt: at,
    lastObservedAt: observed,
    failureCount: 0,
    nextDueAt: at + policy.refreshIntervalMs,
  };
}

export function recordRefreshFailure(state, now, policy = lifecyclePolicy) {
  const at = toMs(now);
  const failureCount = state.failureCount + 1;
  return {
    lastAttemptAt: at,
    lastSuccessAt: state.lastSuccessAt,
    lastObservedAt: state.lastObservedAt,
    failureCount,
    nextDueAt: at + backoffDelayMs(failureCount, policy),
  };
}

/// Last-known-good is reported as CURRENT or STALE with its observation time.
/// A stale value is never reported as current and is never used as a fresh
/// dashboard.
export function lastKnownGoodStatus(state, { clock, policy = lifecyclePolicy } = {}) {
  if (state.lastObservedAt === null) return { status: 'NONE', observedAt: null };
  const age = toMs(clock) - state.lastObservedAt;
  if (age > policy.dashboardStaleAfterMs || age < -futureSkewMs) {
    return { status: 'STALE', observedAt: state.lastObservedAt };
  }
  return { status: 'CURRENT', observedAt: state.lastObservedAt };
}
