importScripts("reader.js");

chrome.storage.local.setAccessLevel({
  accessLevel: "TRUSTED_CONTEXTS"
});

async function schedule() {
  const {enabled} = await chrome.storage.local.get("enabled");
  if (enabled) {
    await chrome.alarms.create("schoologySync", {
      periodInMinutes: 10
    });
  } else {
    await chrome.alarms.clear("schoologySync");
  }
  try {
    await chrome.alarms.create("bridgeKeepAlive", {periodInMinutes: 0.5});
  } catch { /* Keepalive is best effort. */ }
  connectBridge();
}

chrome.runtime.onInstalled.addListener(schedule);
chrome.runtime.onStartup.addListener(schedule);

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.enabled) schedule();
});

const home = "https://example.schoology.com/home";
let running;
let generation = 0;
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.enabled) generation++;
});

async function refresh(version) {
  const {enabled, lastSync} = await chrome.storage.local.get(["enabled", "lastSync"]);
  if (!enabled || version !== generation) return "Auto Sync is off.";
  let id;
  let claimed = false;
  const activated = info => { if (info.tabId === id) claimed = true; };
  chrome.tabs.onActivated.addListener(activated);
  try {
    const tab = await chrome.tabs.create({url: home, active: false});
    id = tab.id;
    let previous;
    for (let attempt = 0; attempt < 20; attempt++) {
      await new Promise(resolve => setTimeout(resolve, 750));
      const current = await chrome.tabs.get(id);
      if (claimed || current.active || generation !== version) return "Check canceled.";
      if (current.status !== "complete" || current.pendingUrl) continue;
      if (current.url !== home) {
        // Leave redirects alone, especially sign-in pages outside our host permission.
        await chrome.storage.local.set({enabled: false});
        return "Auto Sync paused. Check your Schoology sign-in, then turn it back on.";
      }

      const [scan] = await chrome.scripting.executeScript({
        target: {tabId: id}, func: readSchoology
      });
      const items = scan?.result;
      if (!items?.length) { previous = undefined; continue; }
      const fingerprint = JSON.stringify(items);
      if (previous !== fingerprint) { previous = fingerprint; continue; }

      const state = await chrome.storage.local.get(["enabled", "lastSync"]);
      if (!state.enabled || version !== generation || claimed || state.lastSync !== lastSync)
        return "Check superseded.";
      await chrome.storage.local.set({assignments: items, lastSync: Date.now()});
      return "Dashboard read · " + items.length + " visible assignments";
    }
    return "No readable assignments. Check Schoology Home. Saved data unchanged.";
  } finally {
    try {
      const current = id == null ? null : await chrome.tabs.get(id);
      if (!claimed && current && !current.active && !current.pinned &&
          !current.pendingUrl && current.url === home)
        await chrome.tabs.remove(id);
    } catch { /* The user may have closed the tab. */ }
    chrome.tabs.onActivated.removeListener(activated);
  }
}

function checkDashboard() {
  if (!running) {
    running = refresh(generation)
      .catch(() => "Dashboard unavailable. Check Schoology Home.")
      .then(async message => {
        await chrome.storage.local.set({backgroundCheck: {message, at: Date.now()}});
        return message;
      })
      .finally(() => { running = undefined; });
  }
  return running;
}

chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === "schoologySync") return checkDashboard();
  if (alarm.name === "bridgeKeepAlive") connectBridge();
});

chrome.runtime.onMessage.addListener((request, sender, reply) => {
  if (sender.url !== chrome.runtime.getURL("popup.html") || request !== "checkDashboard") return;
  checkDashboard().then(reply, () => reply("Check failed."));
  return true;
});

const bridgeName = "com.aegis.schoology";
const historyURL = "https://example.schoology.com/course/1000000001/materials";
let bridgePort = null;

function bridgeSend(message) {
  if (!bridgePort) return false;
  try { bridgePort.postMessage(message); return true; } catch { return false; }
}

function connectBridge() {
  if (bridgePort || !chrome.runtime?.connectNative) return;
  try {
    const port = chrome.runtime.connectNative(bridgeName);
    bridgePort = port;
    port.onMessage.addListener(message => { handleBridgeRequest(message); });
    port.onDisconnect.addListener(() => {
      if (bridgePort === port) bridgePort = null;
      void chrome.runtime.lastError;
    });
  } catch { bridgePort = null; }
}

function bridgeSleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms));
}

async function findCourseTab() {
  if (!chrome.tabs?.query) return null;
  const tabs = await chrome.tabs.query({url: "https://example.schoology.com/*"});
  const matching = (tabs || []).filter(tab =>
    isWorldHistoryURL(tab.url) || isWorldHistoryURL(tab.pendingUrl));
  if (!matching.length) return null;
  return matching.find(tab => tab.active) || matching[0];
}

async function openCourseTab() {
  const existing = (await chrome.tabs.query({url: "https://example.schoology.com/*"})) || [];
  let tab = existing.find(item =>
    isWorldHistoryURL(item.url) || isWorldHistoryURL(item.pendingUrl));
  let action;
  if (tab) {
    action = "activated";
    if (tab.active === false) await chrome.tabs.update(tab.id, {active: true});
  } else if (existing.length) {
    tab = existing[0];
    action = "navigated";
    await chrome.tabs.update(tab.id, {url: historyURL, active: true});
  } else {
    tab = await chrome.tabs.create({url: historyURL, active: true});
    action = "opened";
  }
  if (tab && chrome.windows?.update && tab.windowId !== undefined) {
    try { await chrome.windows.update(tab.windowId, {focused: true}); } catch { /* Window focus is best effort. */ }
  }
  return {ok: true, action};
}

async function readCourseTab(tabId, timeoutMs) {
  const deadline = Date.now() + (timeoutMs || 8000);
  let last = "empty";
  while (Date.now() < deadline) {
    let tab;
    try { tab = await chrome.tabs.get(tabId); } catch { return {ok: false, error: "tab_closed"}; }
    if (!isWorldHistoryURL(tab.url)) {
      if (tab.status === "complete" && !tab.pendingUrl && !isWorldHistoryURL(tab.pendingUrl))
        return {ok: false, error: "wrong_page"};
      last = "loading";
      await bridgeSleep(250);
      continue;
    }
    if (tab.status !== "complete" || tab.pendingUrl) {
      last = "loading";
      await bridgeSleep(250);
      continue;
    }
    let page;
    try {
      const [response] = await chrome.scripting.executeScript({target: {tabId}, func: readCoursePage});
      page = response?.result;
    } catch {
      last = "unavailable";
      await bridgeSleep(250);
      continue;
    }
    if (page && page.error === "wrong_page") return {ok: false, error: "wrong_page"};
    if (page && !page.error) return {ok: true, page};
    last = page?.error === "loading" ? "loading" : page?.error === "empty" ? "empty" : "unavailable";
    await bridgeSleep(250);
  }
  return {ok: false, error: last === "loading" ? "timeout" : last};
}

async function handleBridgeRequest(request) {
  if (!request || typeof request !== "object" ||
      typeof request.requestId !== "string" || !request.requestId ||
      request.requestId.length > 80) return;
  const requestId = request.requestId;
  if (request.type === "ping") { bridgeSend({type: "pong", requestId}); return; }
  if (request.type === "openCourse") {
    try {
      if (!chrome.tabs?.query || !chrome.tabs?.update) {
        bridgeSend({type: "openCourse", requestId, ok: false, error: "unavailable"});
        return;
      }
      const result = await openCourseTab();
      bridgeSend({type: "openCourse", requestId, ...result});
    } catch {
      bridgeSend({type: "openCourse", requestId, ok: false, error: "unavailable"});
    }
    return;
  }
  if (request.type === "readPage") {
    try {
      if (!chrome.tabs?.query || !chrome.tabs?.get || !chrome.scripting?.executeScript) {
        bridgeSend({type: "page", requestId, ok: false, error: "unavailable"});
        return;
      }
      const tab = await findCourseTab();
      if (!tab) { bridgeSend({type: "page", requestId, ok: false, error: "not_open"}); return; }
      const result = await readCourseTab(tab.id, 8000);
      bridgeSend({type: "page", requestId, ...result});
    } catch {
      bridgeSend({type: "page", requestId, ok: false, error: "unavailable"});
    }
  }
}

chrome.storage.onChanged.addListener(async (changes, area) => {
  if (area !== "local" || !changes.lastSync) return;

  const {enabled, assignments, lastSync} =
    await chrome.storage.local.get([
      "enabled", "assignments", "lastSync"
    ]);

  if (!enabled || !assignments?.length ||
      lastSync !== changes.lastSync.newValue) return;

  try {
    const response = await chrome.runtime.sendNativeMessage(
      "com.aegis.schoology",
      {assignments}
    );

    if (!response?.ok) throw Error("Export rejected");

    await chrome.storage.local.set({
      lastExport: Date.now(),
      exportStatus: "success"
    });
  } catch {
    await chrome.storage.local.set({
      exportStatus: "failed"
    });
  }
});

if (chrome.alarms?.create) {
  try { void chrome.alarms.create("bridgeKeepAlive", {periodInMinutes: 0.5}); } catch { /* Keepalive is best effort. */ }
}
connectBridge();
