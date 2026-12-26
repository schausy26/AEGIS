export const dashboardURL = 'https://example.studentsupporttime.com/SHome#!/app/dashboard';

// Serialized by Chrome in the isolated world. Never read form values or links.
export function inspect(expected) {
  if (location.href !== expected) return 'left';
  const visible = e => e.getClientRects().length && getComputedStyle(e).visibility === 'visible';
  const has = (selector, pattern) => [...document.querySelectorAll(selector)].some(e =>
    visible(e) && pattern.test(e.innerText.trim().replace(/\s+/g, ' ')));
  if (document.readyState !== 'complete' || has('h2', /^loading\.{0,3}$/i)) return 'loading';
  if (!has('h1', /^welcome to crimson hour$/i)) {
    return has('h1,h2,button', /^(sign in|log in|login)$/i) ? 'login' : 'loading';
  }
  return has('div', /^crimson hour sessions not ready or available$/i) ? 'unavailable' : 'ready';
}

// Reload only the operator-selected document. A cached DOM is never restamped.
function refresh(expected) {
  if (location.href !== expected) return false;
  location.reload();
  return true;
}

export async function capturePage({ run, wait, readDashboard, dashboardOptions }) {
  const until = Date.now() + 4200;
  const initial = await run(inspect, [dashboardURL]);
  if (initial.result === 'login') return { result: 'login' };
  if (!['ready', 'unavailable'].includes(initial.result)) return { result: 'unavailable' };
  await run(refresh, [dashboardURL], initial.documentId);
  while (Date.now() < until) {
    await wait();
    let page;
    try { page = await run(inspect, [dashboardURL]); } catch { continue; }
    if (page.documentId === initial.documentId || page.result === 'loading') continue;
    if (page.result === 'login') return { result: 'login' };
    if (page.result !== 'ready') return { result: 'unavailable' };
    const { result: raw } = await run(readDashboard, [dashboardOptions], page.documentId);
    if (raw && !raw.invalid && (raw.empty || raw.sessions?.length)) return { result: 'dashboard', raw };
    if (raw?.invalid) break;
  }
  return { result: 'unavailable' };
}
