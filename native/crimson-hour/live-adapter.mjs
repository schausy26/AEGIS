// Pluggable read-only observation adapter for the UID 501 refresher.
// It accepts only the fixed readDashboard result from an injected approved
// browser capture callback. No browser, network, cookie or credential access
// happens here. Malformed capture data fails closed with a fixed error.
import { dashboardDate } from './sessions.mjs';

const captureKeys = ['result', 'raw'];
const rawKeys = ['dateLabel', 'sessions', 'empty', 'invalid'];
const isPlainObject = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const malformed = () => new Error('MALFORMED_CAPTURE');

function mapCapture(captured, now) {
  if (captured === null || captured === undefined) return { state: 'UNAVAILABLE' };
  if (!isPlainObject(captured)) throw malformed();
  if (Object.keys(captured).some(key => !captureKeys.includes(key))) throw malformed();
  if (captured.result === 'login') {
    if ('raw' in captured) throw malformed();
    return { state: 'UNAUTHENTICATED' };
  }
  if (captured.result === 'unavailable') {
    if ('raw' in captured) throw malformed();
    return { state: 'UNAVAILABLE' };
  }
  if (captured.result !== 'dashboard' || !('raw' in captured)) throw malformed();
  const raw = captured.raw;
  if (raw === null || raw === undefined) return { state: 'UNAVAILABLE' };
  if (!isPlainObject(raw)) throw malformed();
  if (Object.keys(raw).some(key => !rawKeys.includes(key))) throw malformed();
  if ('invalid' in raw) {
    if (raw.invalid === true && Object.keys(raw).length === 1) return { state: 'UNAVAILABLE' };
    throw malformed();
  }
  if (typeof raw.dateLabel !== 'string' || !Array.isArray(raw.sessions)) throw malformed();
  if (!dashboardDate(raw.dateLabel, now)) return { state: 'UNAVAILABLE' };
  const observedAt = now.toISOString();
  if (raw.sessions.length === 0) {
    if (raw.empty !== true) throw malformed();
    return { state: 'EMPTY', dateLabel: raw.dateLabel, sessions: [], empty: true, observedAt };
  }
  if ('empty' in raw) throw malformed();
  return { state: 'POPULATED', dateLabel: raw.dateLabel, sessions: raw.sessions, observedAt };
}

function buildAdapter(capture, now, kind) {
  if (typeof capture !== 'function') throw new Error('NO_CAPTURE');
  if (typeof now !== 'function') throw new Error('BAD_CLOCK');
  return Object.freeze({
    kind,
    async read(signal) {
      const current = now();
      if (!(current instanceof Date) || !Number.isFinite(current.getTime())) throw new Error('BAD_CLOCK');
      let captured;
      try { captured = await capture(signal); } catch { throw new Error('CAPTURE_FAILED'); }
      return mapCapture(captured, current);
    },
  });
}

/// Live adapter for a future approved read-only browser capture callback.
export function createLiveObservationAdapter({ capture, now = () => new Date() } = {}) {
  return buildAdapter(capture, now, 'crimson-live-readonly');
}

/// Offline qualification adapter. It serves scripted capture results in order
/// and reports exhaustion as unavailable. No browser or network is used.
export function createMockObservationAdapter({ captures, now = () => new Date() } = {}) {
  if (!Array.isArray(captures) || captures.length === 0) throw new Error('INVALID_FIXTURE');
  let index = 0;
  const capture = async () => {
    if (index >= captures.length) return null;
    const next = captures[index];
    index += 1;
    return next === null ? null : structuredClone(next);
  };
  return buildAdapter(capture, now, 'offline-fixture');
}
