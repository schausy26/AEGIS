import { readDashboard, dashboardOptions } from './dashboard.mjs';
import { capturePage, dashboardURL } from './capture.mjs';

function show(text, title) {
  void chrome.action.setBadgeText({ text });
  void chrome.action.setTitle({ title: 'AEGIS Crimson Reader — ' + title });
}

// Only fixed labels reach Chrome's UI. Native errors may contain private paths.
function connectionError(message = '') {
  if (/not found|not registered/i.test(message)) return 'Helper registration missing';
  if (/forbidden|not allowed/i.test(message)) return 'Extension ID or policy rejected';
  if (/failed to start/i.test(message)) return 'Chrome could not launch the helper';
  if (/exited/i.test(message)) return 'Helper exited before requesting a read';
  return 'Helper disconnected before requesting a read';
}

let active;
chrome.action.onClicked.addListener(tab => {
  if (active) { active.disconnect(); return; }
  if (tab.url !== dashboardURL || tab.incognito || !Number.isInteger(tab.id)) {
    show('TAB', 'Open the signed-in Crimson Hour dashboard');
    return;
  }
  let port;
  try { port = chrome.runtime.connectNative('com.aegis.crimson'); }
  catch { show('ERR', 'Native messaging unavailable'); return; }
  const target = { tabId: tab.id, frameIds: [0] };
  const session = {};
  active = session;
  const connected = () => active === session;
  let requested = false;
  const end = (failure = '') => {
    if (!connected()) return;
    active = undefined;
    chrome.tabs.onRemoved.removeListener(removed);
    if (failure) show('ERR', failure);
    else show('', 'Stopped');
  };
  function removed(id) { if (id === tab.id && connected()) session.disconnect(); }
  session.disconnect = () => { end(); port.disconnect(); };
  chrome.tabs.onRemoved.addListener(removed);
  port.onDisconnect.addListener(() => {
    const message = chrome.runtime.lastError?.message;
    end(requested ? '' : connectionError(message));
  });
  show('…', 'Connecting to helper');
  let pending = false;
  port.onMessage.addListener(async request => {
    if (!connected() || pending || !Number.isSafeInteger(request?.id)) return;
    requested = true;
    show('ON', 'Helper requested a read');
    pending = true;
    const live = async () => connected() && (await chrome.tabs.get(tab.id)).url === dashboardURL && connected();
    const run = async (func, args = [], documentId) => {
      if (!await live()) throw Error('LEFT_DASHBOARD');
      const results = await chrome.scripting.executeScript({
        target: documentId ? { tabId: tab.id, documentIds: [documentId] } : target, func, args,
      });
      if (results.length !== 1 || !results[0].documentId || !await live()) throw Error('UNAVAILABLE');
      return results[0];
    };
    try {
      const capture = await capturePage({
        run, readDashboard, dashboardOptions,
        wait: () => new Promise(resolve => setTimeout(resolve, 150)),
      });
      if (connected()) port.postMessage({ id: request.id, capture });
    } catch {
      if (connected()) {
        port.postMessage({ id: request.id, capture: { result: 'unavailable' } });
        if (!await live().catch(() => false)) session.disconnect();
      }
    } finally { pending = false; }
  });
});
