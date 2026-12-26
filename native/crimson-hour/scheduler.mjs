// Phase 5.2 snapshot refresh scheduler. Pure stepping logic around the Phase 5
// lifecycle policy. The caller owns the timer, the provider callback and the
// publication step. Tests use the offline mock provider and a test publisher.
// No timer, network request, browser state, credential or Messages access is
// performed here.
import {
  createRefreshState, isFresh, isRefreshDue, lastKnownGoodStatus,
  lifecyclePolicy, recordRefreshFailure, recordRefreshSuccess, snapshotLimits,
} from './snapshot.mjs';
import { observationToDocument, readProviderObservation, readProviderObservationAsync } from './provider.mjs';

function toMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : NaN;
}

function iso(ms) {
  return new Date(ms).toISOString();
}

/// Create one scheduler instance. `read` is the injected provider callback
/// (for example the offline `createMockPortalProvider().read`). `publish`
/// receives the validated document and its bounded text so the caller can use
/// the existing atomic snapshot publication. Every failure uses capped
/// exponential backoff; a stale observation is refused and never republished as
/// current data.
export function createRefreshScheduler({ read, publish, policy = lifecyclePolicy,
                                          now = () => Date.now(), state = null } = {}) {
  if (typeof read !== 'function') throw new Error('NO_PROVIDER');
  if (typeof publish !== 'function') throw new Error('NO_PUBLISH');
  if (now === null || typeof now !== 'function') throw new Error('BAD_CLOCK');
  let current = state ?? createRefreshState(iso(toMs(now())));
  let inFlight = null;

  const fail = (at, reason) => {
    current = recordRefreshFailure(current, at, policy);
    return {
      ok: false, action: 'failure', reason,
      nextDueAt: current.nextDueAt, state: current,
      status: lastKnownGoodStatus(current, { clock: iso(at), policy }),
    };
  };

  return Object.freeze({
    get state() {
      return current;
    },
    status() {
      return lastKnownGoodStatus(current, { clock: iso(toMs(now())), policy });
    },
    nextDueAt() {
      return current.nextDueAt;
    },
    tick(at = now()) {
      if (inFlight) return { ok: false, action: 'refused', reason: 'BUSY', state: current };
      const time = toMs(at);
      if (!Number.isFinite(time)) {
        return { ok: false, action: 'refused', reason: 'BAD_CLOCK', state: current };
      }
      if (!isRefreshDue(current, time)) {
        return { ok: false, action: 'not_due', nextDueAt: current.nextDueAt, state: current };
      }
      const clock = iso(time);
      const observation = readProviderObservation({ read, clock });
      if (!observation.ok) return fail(time, observation.reason);
      const { document, snapshot } = observation;
      const observedAt = snapshot.observedAt ?? document.observedAt;
      const windowMs = document.state === 'DASHBOARD'
        ? policy.dashboardStaleAfterMs : policy.stateStaleAfterMs;
      if (!observedAt || !isFresh(observedAt, clock, windowMs)) {
        return fail(time, 'STALE_OBSERVATION');
      }
      const text = JSON.stringify(document) + '\n';
      if (Buffer.byteLength(text, 'utf8') > snapshotLimits.maxBytes) {
        return fail(time, 'TOO_LARGE');
      }
      try {
        publish(document, text);
      } catch {
        return fail(time, 'PUBLISH_FAILED');
      }
      current = recordRefreshSuccess(current, { now: time, observedAt }, policy);
      return {
        ok: true, action: 'published', nextDueAt: current.nextDueAt,
        state: current, document, text,
        status: lastKnownGoodStatus(current, { clock, policy }),
      };
    },
    get busy() {
      return inFlight !== null;
    },
    tickAsync(at = now(), { signal, timeoutMs } = {}) {
      if (inFlight !== null) {
        return Promise.resolve({ ok: false, action: 'refused', reason: 'BUSY',
          nextDueAt: current.nextDueAt, state: current });
      }
      const run = (async () => {
        const time = toMs(at);
        if (!Number.isFinite(time)) {
          return { ok: false, action: 'refused', reason: 'BAD_CLOCK', state: current };
        }
        if (!isRefreshDue(current, time)) {
          return { ok: false, action: 'not_due', nextDueAt: current.nextDueAt, state: current };
        }
        const clock = iso(time);
        const observation = await readProviderObservationAsync({ read, clock, timeoutMs, signal });
        if (signal?.aborted || observation.reason === 'CANCELLED') {
          return { ok: false, action: 'cancelled', reason: 'CANCELLED', state: current };
        }
        // Publishing an error snapshot must not advance last-known-good.
        function unavailable(reason) {
          const state = reason === 'AUTHENTICATION_REQUIRED' ? 'UNAUTHENTICATED' : 'UNAVAILABLE';
          const errorState = observationToDocument({ state }, { clock });
          if (!errorState.ok) return fail(time, reason);
          try {
            publish(errorState.document, JSON.stringify(errorState.document) + '\n');
          } catch { return fail(time, 'PUBLISH_FAILED'); }
          return fail(time, reason);
        }
        if (!observation.ok) return unavailable(observation.reason);
        const { document } = observation;
        const observedAt = document.observedAt;
        // Capture can begin a few milliseconds after the tick starts.
        const finished = Math.max(time, toMs(now()));
        if (Date.parse(observedAt) > finished ||
            !isFresh(observedAt, iso(finished), document.state === 'DASHBOARD'
              ? policy.dashboardStaleAfterMs : policy.stateStaleAfterMs)) {
          return unavailable('STALE_OBSERVATION');
        }
        if (document.state !== 'DASHBOARD') return unavailable(document.state);
        const text = JSON.stringify(document) + '\n';
        if (Buffer.byteLength(text, 'utf8') > snapshotLimits.maxBytes) {
          return unavailable('TOO_LARGE');
        }
        try {
          publish(document, text);
        } catch {
          return fail(time, 'PUBLISH_FAILED');
        }
        current = recordRefreshSuccess(current, { now: finished, observedAt }, policy);
        return {
          ok: true, action: 'published', nextDueAt: current.nextDueAt,
          state: current, document, text,
          status: lastKnownGoodStatus(current, { clock: iso(finished), policy }),
        };
      })().finally(() => { inFlight = null; });
      inFlight = run;
      return run;
    },
  });
}
