import { dashboardDate, dateLabel } from './sessions.mjs';

// This function is serialized into the browser by Playwright. It reads only
// the rendered dashboard, following the prototype's read-only DOM approach.
export function readDashboard({ datePattern }) {
  const clean = value => String(value ?? '').replace(/\s+/g, ' ').trim();
  const visible = element => element.getClientRects().length > 0 &&
    getComputedStyle(element).visibility === 'visible';
  const label = new RegExp(datePattern);
  const anchors = [...document.querySelectorAll('a')].filter(visible);
  const dateTabs = anchors.filter(anchor => label.test(clean(anchor.innerText)));
  const selected = dateTabs.filter(anchor => anchor.getAttribute('aria-selected') === 'true' ||
    anchor.classList.contains('active') || anchor.parentElement.classList.contains('active'));
  const dateTab = dateTabs.length === 1 ? dateTabs[0] : selected.length === 1 ? selected[0] : null;
  const heading = [...document.querySelectorAll('h1, h2, [role=heading]')]
    .some(element => visible(element) && /^welcome to crimson hour$/i.test(clean(element.innerText)));
  if (!heading || !dateTab) return null;

  const marks = new Map();
  const closedStatus = /^(?:session full|session unavailable|sign-up closed|registration closed)$/i;
  for (const element of document.querySelectorAll('button, [role=button], span, div, small, strong, p, label')) {
    if (!visible(element)) continue;
    const text = clean(element.innerText);
    const signup = element.matches('button, [role=button]') && /^sign-up$/i.test(text);
    if (!signup && !closedStatus.test(text)) continue;
    // Status text can appear in several nested elements. Only the innermost
    // status element represents a row; a Sign-Up button represents itself.
    if (!signup && [...element.children].some(child => visible(child) && closedStatus.test(clean(child.innerText)))) continue;
    let card = element.parentElement;
    while (card && card !== document.body) {
      const links = [...card.querySelectorAll('a')].filter(visible);
      if (links.length > 1) break;
      if (links.length === 1 && !dateTabs.includes(links[0])) {
        const [titleLink] = links;
        const teacherLines = [];
        const walker = document.createTreeWalker(card, NodeFilter.SHOW_TEXT);
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          if (titleLink.contains(node)) break;
          const parent = node.parentElement;
          const value = clean(node.textContent);
          if (value && visible(parent) && !parent.closest('button, [role=button], a') &&
              !closedStatus.test(value)) teacherLines.push(value);
        }
        if (teacherLines.length > 0) {
          const title = clean(titleLink.innerText);
          const teacher = teacherLines[0];
          const enabled = signup && !element.matches(':disabled, [aria-disabled=true]');
          if (!title || title.length > 250 || teacher.length > 120) {
            return { invalid: true };
          }
          if (marks.has(titleLink)) return { invalid: true };
          const availability = enabled ? 'OPEN' : /^session full$/i.test(text) ? 'FULL' : 'UNAVAILABLE';
          marks.set(titleLink, { card, teacher, title, availability });
          if (marks.size > 300) return { invalid: true };
          break;
        }
      }
      card = card.parentElement;
    }
  }
  if (!marks.size) return { dateLabel: clean(dateTab.innerText), sessions: [],
    empty: [...document.querySelectorAll('p, span, div')].some(element =>
      visible(element) && /^no (?:available )?sessions(?: (?:available|found))?\.?$/i.test(clean(element.innerText))) };

  const rows = [...marks.values()];
  const list = (element) => element.closest('ul, ol, [role=list]');
  const group = list(rows[0].card);
  if (!group || rows.some(row => list(row.card) !== group)) return { invalid: true };
  // A changed row with no recognized control must not silently disappear.
  const groupLinks = [...group.querySelectorAll('a')].filter(visible);
  if (groupLinks.length !== marks.size || groupLinks.some(link => !marks.has(link))) return { invalid: true };
  const sessions = [];
  for (const { card, ...session } of rows) {
    let item = card;
    while (item.parentElement !== group) item = item.parentElement;
    if ([...item.querySelectorAll('a')].filter(visible).length !== 1) return { invalid: true };
    const counts = [...item.innerText.matchAll(/Spots remaining:\s*(\d+)/gi)];
    if (counts.length > 1 || counts[0]?.[1].length > 5) return { invalid: true };
    const spotsRemaining = counts.length ? Number(counts[0][1]) : null;
    const availability = spotsRemaining === 0 && session.availability === 'OPEN' ? 'UNAVAILABLE' : session.availability;
    sessions.push({ ...session, availability, spotsRemaining });
  }
  return { dateLabel: clean(dateTab.innerText), sessions };
}

export function interpretDashboard(raw, now = new Date()) {
  const date = raw && !raw.invalid && dashboardDate(raw.dateLabel, now);
  if (!date || (!raw.sessions.length && !raw.empty)) return null;
  return { date, observedAt: now.toISOString(), sessions: raw.sessions };
}

export const dashboardOptions = { datePattern: dateLabel.source };
