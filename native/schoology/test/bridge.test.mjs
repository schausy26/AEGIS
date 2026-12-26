import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import vm from "node:vm";
import {spawn, spawnSync} from "node:child_process";
import {fileURLToPath} from "node:url";
import {readFileSync} from "node:fs";

const root = fileURLToPath(new URL("../", import.meta.url));
const background = readFileSync(new URL("../chrome/background.js", import.meta.url), "utf8");
const reader = readFileSync(new URL("../chrome/reader.js", import.meta.url), "utf8");
const now = Date.UTC(2026, 11, 22, 16, 0, 0);
const page = {
  url: "https://example.schoology.com/course/1000000001/materials",
  title: "World History", course: "World History", scannedAt: now,
  assignments: [], deadlines: [], folders: [], agenda: [], sources: [], text: "Course page"
};

function worker(tabs, options = {}) {
  const event = () => {
    const callbacks = new Set();
    return {
      addListener: fn => callbacks.add(fn), removeListener: fn => callbacks.delete(fn),
      emit: (...args) => Promise.all([...callbacks].map(fn => fn(...args)))
    };
  };
  const port = {onMessage: event(), onDisconnect: event(), postMessage: message => port.sent.push(message), sent: []};
  const onChanged = event(), onAlarm = event(), onActivated = event();
  const calls = {created: [], updated: [], query: 0, focused: 0};
  const chrome = {
    alarms: {onAlarm, clear: async () => {}, create: async () => {}},
    runtime: {
      onStartup: event(), onInstalled: event(), onMessage: event(),
      sendNativeMessage: async () => ({ok: true}), connectNative: () => port, lastError: undefined
    },
    storage: {
      onChanged, local: {
        setAccessLevel() {}, get: async () => ({enabled: false}),
        set: async data => { await onChanged.emit(Object.fromEntries(Object.entries(data)
          .map(([key, newValue]) => [key, {newValue}])), "local"); }
      }
    },
    windows: {update: async () => { calls.focused++; return {}; }},
    tabs: {
      onActivated, onUpdated: event(),
      query: async () => { calls.query++; return tabs; },
      get: async id => tabs.find(tab => tab.id === id),
      update: async (id, changes) => {
        calls.updated.push({id, changes});
        const tab = tabs.find(item => item.id === id);
        if (tab) Object.assign(tab, changes);
        return tab;
      },
      create: async changes => {
        const tab = {id: 99, windowId: 1, active: true, status: "complete", ...changes};
        tabs.push(tab); calls.created.push(changes); return tab;
      }
    },
    scripting: {
      executeScript: async ({func}) => {
        calls.executed = (calls.executed || 0) + 1;
        if (options.page) return [{result: options.page}];
        return [{result: typeof func === "function" ? page : null}];
      }
    }
  };
  const context = {chrome, URL, setTimeout, console, importScripts() {}};
  vm.runInNewContext(reader, context);
  vm.runInNewContext(background, context);
  return {port, calls, context};
}

async function request(port, message) {
  port.onMessage.emit(message);
  for (let i = 0; i < 100; i++) {
    await new Promise(resolve => setTimeout(resolve, 5));
    const found = port.sent.find(item => item.requestId === message.requestId);
    if (found) return JSON.parse(JSON.stringify(found));
  }
  throw Error("No bridge reply");
}

test("extension reuses an existing World History tab and reads structured page data", async () => {
  const tabs = [{id: 7, windowId: 2, active: false, status: "complete",
    url: "https://example.schoology.com/course/1000000001/materials"}];
  const {port, calls} = worker(tabs);
  const reply = await request(port, {v: 1, type: "readPage", requestId: "r1"});
  assert.equal(reply.ok, true);
  assert.equal(reply.page.text, "Course page");
  assert.equal(calls.created.length, 0);
  assert.equal(calls.updated.length, 0);
});

test("extension waits for page loading before reading", async () => {
  const tabs = [{id: 7, windowId: 2, active: true, status: "loading",
    url: "https://example.schoology.com/course/1000000001/materials"}];
  const {port, calls} = worker(tabs, {page});
  const pending = request(port, {v: 1, type: "readPage", requestId: "r2"});
  await new Promise(resolve => setTimeout(resolve, 60));
  tabs[0].status = "complete";
  const reply = await pending;
  assert.equal(reply.ok, true);
  assert.equal(calls.created.length, 0);
});

test("extension reports an explicit error when the World History tab is not open", async () => {
  const tabs = [{id: 3, windowId: 1, active: true, status: "complete",
    url: "https://example.schoology.com/home"}];
  const {port} = worker(tabs);
  const reply = await request(port, {v: 1, type: "readPage", requestId: "r3"});
  assert.deepEqual(reply, {type: "page", requestId: "r3", ok: false, error: "not_open"});
});

test("extension opens navigation in an existing Schoology tab without a duplicate", async () => {
  const tabs = [{id: 3, windowId: 1, active: true, status: "complete",
    url: "https://example.schoology.com/home"}];
  const {port, calls} = worker(tabs);
  const reply = await request(port, {v: 1, type: "openCourse", requestId: "r4"});
  assert.equal(reply.ok, true);
  assert.equal(reply.action, "navigated");
  assert.equal(calls.created.length, 0);
  assert.equal(calls.updated.length, 1);
  assert.equal(calls.updated[0].changes.url,
    "https://example.schoology.com/course/1000000001/materials");
});

test("extension activates an existing World History tab for navigation", async () => {
  const tabs = [{id: 8, windowId: 2, active: false, status: "complete",
    url: "https://example.schoology.com/course/1000000001/assignments"}];
  const {port, calls} = worker(tabs);
  const reply = await request(port, {v: 1, type: "openCourse", requestId: "r5"});
  assert.deepEqual(reply, {type: "openCourse", requestId: "r5", ok: true, action: "activated"});
  assert.equal(calls.created.length, 0);
  assert.equal(calls.updated.length, 1);
  assert.equal(calls.updated[0].id, 8);
  assert.equal(calls.updated[0].changes.active, true);
});

test("extension creates one tab only when no Schoology tab exists", async () => {
  const tabs = [];
  const {port, calls} = worker(tabs);
  const reply = await request(port, {v: 1, type: "openCourse", requestId: "r6"});
  assert.equal(reply.action, "opened");
  assert.equal(calls.created.length, 1);
});

function frame(data) {
  const body = Buffer.from(JSON.stringify(data));
  const header = Buffer.alloc(4);
  header.writeUInt32LE(body.length);
  return Buffer.concat([header, body]);
}

function socketRequest(socketPath, message) {
  return new Promise((resolve, reject) => {
    const client = net.connect({path: socketPath});
    let buffer = Buffer.alloc(0);
    client.on("error", reject);
    client.on("connect", () => client.write(frame(message)));
    client.on("data", chunk => {
      buffer = Buffer.concat([buffer, chunk]);
      if (buffer.length < 4) return;
      const size = buffer.readUInt32LE(0);
      if (buffer.length < size + 4) return;
      client.end();
      resolve(JSON.parse(buffer.subarray(4, size + 4).toString()));
    });
  });
}

test("native host relays voice request over the socket and validates page data", async t => {
  const home = fs.mkdtempSync("/tmp/schoology-bridge-");
  t.after(() => fs.rmSync(home, {recursive: true, force: true}));
  const origin = "chrome-extension://" + "a".repeat(32) + "/";
  const dir = path.join(home, "Library/Application Support/AEGIS/Schoology");
  const socketPath = path.join(dir, "bridge.sock");
  const child = spawn(process.execPath, ["chrome-host.mjs", origin], {
    cwd: root,
    env: {...process.env, HOME: home, AEGIS_SCHOOLOGY_ORIGIN: origin},
    stdio: ["pipe", "pipe", "inherit"]
  });
  t.after(() => child.kill());
  let out = Buffer.alloc(0);
  const waiting = [];
  child.stdout.on("data", chunk => {
    out = Buffer.concat([out, chunk]);
    while (out.length >= 4) {
      const size = out.readUInt32LE(0);
      if (out.length < size + 4) break;
      const message = JSON.parse(out.subarray(4, size + 4).toString());
      out = out.subarray(size + 4);
      const resolve = waiting.shift();
      if (resolve) resolve(message);
    }
  });
  const nextFromHost = () => new Promise(resolve => waiting.push(resolve));

  for (let i = 0; i < 100 && !fs.existsSync(socketPath); i++)
    await new Promise(resolve => setTimeout(resolve, 10));
  assert.ok(fs.existsSync(socketPath), "bridge socket was not created");
  assert.equal(fs.statSync(socketPath).mode & 0o777, 0o600);

  const responsePromise = socketRequest(socketPath, {v: 1, type: "readPage"});
  const ask = await nextFromHost();
  assert.equal(ask.type, "readPage");
  assert.equal(typeof ask.requestId, "string");
  child.stdin.write(frame({type: "page", requestId: ask.requestId, ok: true, page}));
  const response = await responsePromise;
  assert.equal(response.ok, true);
  assert.equal(response.page.url, page.url);
  assert.deepEqual(response.page.assignments, []);

  const invalidPromise = socketRequest(socketPath, {v: 1, type: "readPage"});
  const askInvalid = await nextFromHost();
  child.stdin.write(frame({type: "page", requestId: askInvalid.requestId, ok: true,
    page: {...page, url: "https://example.schoology.com/course/123/materials"}}));
  assert.deepEqual(await invalidPromise, {ok: false, error: "invalid_page"});

  const bad = await socketRequest(socketPath, {v: 9, type: "readPage"});
  assert.deepEqual(bad, {ok: false, error: "invalid_request"});
  child.stdin.end();
});

test("native host rejects wrong extension origin even with a bridge", () => {
  const home = fs.mkdtempSync("/tmp/schoology-bridge-");
  const origin = "chrome-extension://" + "a".repeat(32) + "/";
  const child = spawnSync(process.execPath, ["chrome-host.mjs", origin], {
    cwd: root,
    env: {...process.env, HOME: home, AEGIS_SCHOOLOGY_ORIGIN: "chrome-extension://" + "b".repeat(32) + "/"},
    input: frame({assignments: []}), timeout: 3000
  });
  fs.rmSync(home, {recursive: true, force: true});
  assert.equal(child.status, 1);
  assert.equal(child.stdout.length, 0);
});
