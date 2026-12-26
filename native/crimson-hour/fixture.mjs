// Clearly fictional Crimson Hour fixtures for the offline lookup path.
// No live portal data, student records, credentials or browser state is read.
// The base date labels and row shapes follow the verified dashboard reader.
import { interpretDashboard } from './dashboard.mjs';
import { lookup } from './sessions.mjs';

export const staleAfterMs = 5 * 60 * 1000;
export const futureSkewMs = 60 * 1000;

const makeSession = (title, teacher, room, availability, spotsRemaining) => ({
  title, teacher, room, availability, spotsRemaining,
});

export const syntheticFixtures = {
  '2026-12-08': {
    raw: {
      dateLabel: 'Tue Dec 8',
      sessions: [
        makeSession('Math Help', 'Grace Example', 'F12', 'OPEN', 7),
        makeSession('Quiet Study', 'Grace Example', null, 'OPEN', null),
        makeSession('Math Help', 'Rider Example', null, 'FULL', null),
        makeSession('Retake', 'Smith Example', 'B2', 'UNAVAILABLE', null),
        makeSession('Study Hall', 'Lee Example', undefined, 'UNKNOWN', null),
        makeSession('Robotics Lab', 'Ford Example', 'A1', 'OPEN', 3),
      ],
    },
    observedAt: '2026-12-08T15:00:00.000Z',
    clock: '2026-12-08T15:01:00.000Z',
  },
  '2026-12-09': {
    raw: {
      dateLabel: 'Wed Dec 9',
      sessions: [
        makeSession('Science Lab', 'Aurora Example', 'C3', 'OPEN', 2),
        makeSession('Math Help', 'Grace Example', 'F12', 'OPEN', 4),
      ],
    },
    observedAt: '2026-12-09T16:00:00.000Z',
    clock: '2026-12-09T16:00:30.000Z',
  },
  '2026-12-10': {
    raw: {
      dateLabel: 'Thu Dec 10',
      sessions: [
        makeSession('超長いタイトル🎓 Math Help Session With Many Words',
          'Grace Example', 'F12', 'OPEN', 7),
      ],
    },
    observedAt: '2026-12-10T17:00:00.000Z',
    clock: '2026-12-10T17:01:00.000Z',
  },
  '2026-12-11': {
    raw: { dateLabel: 'Fri Dec 11', sessions: [], empty: true },
    observedAt: '2026-12-11T15:00:00.000Z',
    clock: '2026-12-11T15:01:00.000Z',
  },
  '2026-12-12': {
    raw: {
      dateLabel: 'Sat Dec 12',
      sessions: [
        makeSession('Math Help', 'Grace Example', 'F12', 'OPEN', 1),
      ],
    },
    // Observed one hour before its fixture clock: stale by design.
    observedAt: '2026-12-12T15:00:00.000Z',
    clock: '2026-12-12T16:00:00.000Z',
  },
};

const allowedAvailability = new Set(['OPEN', 'FULL', 'UNAVAILABLE', 'UNKNOWN']);
const unsafeText = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/;

function safeText(value, maxLength) {
  return typeof value === 'string' && value.length > 0 && value.length <= maxLength &&
    !unsafeText.test(value) && !value.includes('<|') && !value.includes('|>');
}

function normalizeRoom(value) {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'string') throw new Error('INVALID_ROOM');
  const room = value.trim();
  if (room === '') return null;
  if (room.length > 60 || !safeText(room, 60)) throw new Error('INVALID_ROOM');
  return room;
}

export function normalizeSessions(sessions) {
  if (!Array.isArray(sessions)) throw new Error('INVALID_SESSIONS');
  const result = [];
  for (const session of sessions) {
    if (!session || typeof session !== 'object' || Array.isArray(session)) {
      throw new Error('INVALID_SESSION');
    }
    const { title, teacher, room, availability, spotsRemaining } = session;
    if (!safeText(title, 250) || !safeText(teacher, 120)) {
      throw new Error('INVALID_SESSION_TEXT');
    }
    if (typeof availability !== 'string' || !allowedAvailability.has(availability)) {
      throw new Error('INVALID_AVAILABILITY');
    }
    let spots = null;
    if (spotsRemaining !== undefined && spotsRemaining !== null) {
      if (!Number.isInteger(spotsRemaining) || spotsRemaining < 0 || spotsRemaining > 99_999) {
        throw new Error('INVALID_SPOTS');
      }
      spots = spotsRemaining;
    }
    // Conflicting availability fails closed instead of showing a misleading row.
    if (availability === 'OPEN' && spots === 0) throw new Error('CONFLICTING_AVAILABILITY');
    if (availability !== 'OPEN' && spots !== null && spots > 0) {
      throw new Error('CONFLICTING_AVAILABILITY');
    }
    result.push({
      title, teacher, room: normalizeRoom(room), availability,
      spotsRemaining: spots,
    });
  }
  return result;
}

const timestampPattern = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?(Z|[+-](\d{2}):(\d{2}))$/;

// Strict ISO timestamp parsing. Impossible dates such as Feb 30 are rejected
// instead of allowing JavaScript Date normalization to roll them forward.
export function parseTimestamp(value) {
  if (value instanceof Date) {
    if (!Number.isFinite(value.getTime())) throw new Error('BAD_TIMESTAMP');
    return new Date(value.getTime());
  }
  if (typeof value !== 'string') throw new Error('BAD_TIMESTAMP');
  const match = timestampPattern.exec(value);
  if (!match) throw new Error('BAD_TIMESTAMP');
  const [, year, month, day, hour, minute, second, fraction, zone,
    offsetHour, offsetMinute] = match;
  const y = Number(year);
  const mo = Number(month);
  const d = Number(day);
  const h = Number(hour);
  const mi = Number(minute);
  const s = Number(second);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59) {
    throw new Error('BAD_TIMESTAMP');
  }
  let offset = 0;
  if (zone !== 'Z') {
    const oh = Number(offsetHour);
    const om = Number(offsetMinute);
    if (oh > 23 || om > 59) throw new Error('BAD_TIMESTAMP');
    offset = (oh * 60 + om) * 60_000 * (zone[0] === '+' ? 1 : -1);
  }
  const ms = fraction ? Number(fraction.padEnd(3, '0')) : 0;
  const date = new Date(0);
  date.setUTCFullYear(y, mo - 1, d);
  date.setUTCHours(h, mi, s, ms);
  if (date.getUTCFullYear() !== y || date.getUTCMonth() !== mo - 1 ||
      date.getUTCDate() !== d || date.getUTCHours() !== h ||
      date.getUTCMinutes() !== mi || date.getUTCSeconds() !== s) {
    throw new Error('BAD_TIMESTAMP');
  }
  return new Date(date.getTime() - offset);
}

const normalized = value => value.normalize('NFKC').trim().replace(/\s+/g, ' ').toLowerCase();

function emptyResult(kind, displayedDate = null, observedAt = null) {
  return { kind, displayedDate, observedAt, sessions: [], total: 0, page: 1, totalPages: 0 };
}

/// Run the reused dashboard interpreter and lookup against a provider snapshot.
/// `snapshot` is one of:
///   { state: 'DASHBOARD', raw, observedAt, clock }
///   { state: 'AUTHENTICATION_REQUIRED' }
///   { state: 'PROVIDER_UNAVAILABLE' }
/// Request dates never change the fixture observation time.
export function runLookup(snapshot, request) {
  if (!snapshot || typeof snapshot !== 'object') {
    return emptyResult('PROVIDER_UNAVAILABLE');
  }
  if (snapshot.state === 'AUTHENTICATION_REQUIRED') {
    return emptyResult('AUTHENTICATION_REQUIRED');
  }
  if (snapshot.state === 'PROVIDER_UNAVAILABLE') {
    return emptyResult('PROVIDER_UNAVAILABLE');
  }
  if (snapshot.state !== 'DASHBOARD') return emptyResult('INVALID_DATA');
  try {
    const observed = parseTimestamp(snapshot.observedAt);
    const clock = parseTimestamp(snapshot.clock);
    if (observed.getTime() > clock.getTime() + futureSkewMs) {
      return emptyResult('INVALID_DATA');
    }
    const dashboard = interpretDashboard(snapshot.raw, observed);
    if (!dashboard) return emptyResult('INVALID_DATA');
    const sessions = normalizeSessions(dashboard.sessions);
    if (clock.getTime() - observed.getTime() > staleAfterMs) {
      return emptyResult('STALE', dashboard.date, dashboard.observedAt);
    }
    // A confirmed empty date stays NO_SESSIONS even when filters are applied.
    if (sessions.length === 0) {
      if (request.date && request.date !== dashboard.date) {
        return emptyResult('DATE_NOT_DISPLAYED', dashboard.date, dashboard.observedAt);
      }
      return emptyResult('NO_SESSIONS', dashboard.date, dashboard.observedAt);
    }
    if (request.date && request.date !== dashboard.date) {
      return emptyResult('DATE_NOT_DISPLAYED', dashboard.date, dashboard.observedAt);
    }
    // Match whole normalized words or contiguous word phrases, not arbitrary
    // substrings inside words (for example, "ath" must not match "Math Help").
    const phrase = value => normalized(value).split(' ').filter(Boolean);
    const containsPhrase = (text, filter) => {
      const words = phrase(text);
      const wanted = phrase(filter);
      if (wanted.length === 0 || wanted.length > words.length) return false;
      for (let start = 0; start <= words.length - wanted.length; start += 1) {
        if (wanted.every((word, offset) => words[start + offset] === word)) return true;
      }
      return false;
    };
    const terms = Array.isArray(request.titleAny) ? request.titleAny : [];
    const selectedSessions = sessions.filter(session => {
      if (request.teacher && !containsPhrase(session.teacher, request.teacher)) return false;
      if (terms.length > 0) {
        return terms.some(term => containsPhrase(session.title, term));
      }
      if (request.title && !containsPhrase(session.title, request.title)) return false;
      return true;
    });
    if (selectedSessions.length === 0) {
      return emptyResult('NO_MATCH', dashboard.date, dashboard.observedAt);
    }
    const found = lookup({ ...dashboard, sessions: selectedSessions },
      { date: request.date });
    if (found.status === 'DATE_NOT_DISPLAYED') {
      return emptyResult('DATE_NOT_DISPLAYED', found.displayedDate, found.observedAt);
    }
    if (found.status === 'NO_SESSIONS') {
      return emptyResult('NO_SESSIONS', found.displayedDate, found.observedAt);
    }
    if (found.status === 'NO_MATCH' || found.sessions.length === 0) {
      return emptyResult('NO_MATCH', found.displayedDate, found.observedAt);
    }
    return {
      kind: 'RESULT',
      displayedDate: found.displayedDate,
      observedAt: found.observedAt,
      sessions: found.sessions,
      total: found.sessions.length,
      page: 1,
      totalPages: found.sessions.length,
    };
  } catch {
    return emptyResult('INVALID_DATA');
  }
}

/// The synthetic provider serves a fixture dashboard for a known displayed date.
/// Other dates receive the base dashboard so lookup reports DATE_NOT_DISPLAYED,
/// never an unobserved date with zero sessions.
export function snapshotForDate(date) {
  const selected = syntheticFixtures[date] ?? syntheticFixtures['2026-12-08'];
  return { state: 'DASHBOARD', ...selected };
}

/// One row per reply keeps the 96-byte bound deterministic. Pagination uses
/// the same date and filters with page=N (1-based).
export function selectPage(result, page) {
  if (result.kind !== 'RESULT') return { ...result, page: 1, totalPages: 0 };
  const total = result.sessions.length;
  if (!Number.isInteger(page) || page < 1 || page > total) {
    return {
      ...result,
      kind: 'PAGE_OUT_OF_RANGE',
      sessions: [],
      total,
      page: Number.isInteger(page) ? page : 0,
      totalPages: total,
    };
  }
  return {
    ...result,
    sessions: [result.sessions[page - 1]],
    total,
    page,
    totalPages: total,
  };
}
