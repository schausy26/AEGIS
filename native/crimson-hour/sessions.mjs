const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const dayMs = 86_400_000;
const localDate = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Chicago',
  year: 'numeric', month: '2-digit', day: '2-digit' });
export const dateLabel = /^(Sun|Mon|Tue|Wed|Thu|Fri|Sat) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (\d{1,2})(?:,? (\d{4}))?$/;

export function dashboardDate(label, now = new Date()) {
  const match = dateLabel.exec(label);
  if (!match) return null;
  const [, dayName, monthName, dayString, yearString] = match;
  const [year, month, day] = localDate.format(now).split('-').map(Number);
  const reference = Date.UTC(year, month - 1, day);
  const candidateYears = yearString ? [Number(yearString)] : [year - 1, year, year + 1];
  const monthIndex = months.indexOf(monthName);
  const options = candidateYears.map(candidate => new Date(Date.UTC(candidate, monthIndex, Number(dayString))))
    .filter(date => date.getUTCMonth() === monthIndex && weekdays[date.getUTCDay()] === dayName &&
      (yearString || Math.abs(+date - reference) <= 183 * dayMs));
  return options.length === 1 ? options[0].toISOString().slice(0, 10) : null;
}

const normalized = value => value.normalize('NFKC').trim().replace(/\s+/g, ' ').toLowerCase();

export function validDate(date) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return false;
  const parsed = new Date(`${date}T00:00:00Z`);
  return Number.isFinite(+parsed) && parsed.toISOString().slice(0, 10) === date;
}

export function lookup(dashboard, { date, teacher, title }) {
  const common = { displayedDate: dashboard.date, observedAt: dashboard.observedAt };
  if (date && date !== dashboard.date) return { ...common, status: 'DATE_NOT_DISPLAYED', sessions: [] };
  const sessions = dashboard.sessions.filter(session =>
    (!teacher || normalized(session.teacher).includes(normalized(teacher))) &&
    (!title || normalized(session.title).includes(normalized(title))));
  let status = 'LISTED';
  if (teacher || title) {
    if (sessions.length === 0) status = 'NO_MATCH';
    else if (sessions.length > 1) status = 'AMBIGUOUS';
    else status = sessions[0].availability;
  } else if (sessions.length === 0) status = 'NO_SESSIONS';
  return { ...common, status, sessions };
}
