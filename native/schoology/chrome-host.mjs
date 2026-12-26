#!/usr/local/bin/node
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import {randomUUID} from "node:crypto";
import {saveStatuses} from "./statuses.mjs";
import {saveSnapshot, saveAgenda} from "./snapshot.mjs";
import {allowedBridgeError, validateCoursePage} from "./page.mjs";

const origin = process.argv[2];

if (!/^chrome-extension:\/\/[a-p]{32}\/$/.test(origin) ||
    origin !== process.env.AEGIS_SCHOOLOGY_ORIGIN) {
  process.exit(1);
}

const limit = 262144;
const requestLimit = 4096;
const directory = path.join(os.homedir(), "Library/Application Support/AEGIS/Schoology");
const socketPath = path.join(directory, "bridge.sock");
const pending = new Map();
let buffer = Buffer.alloc(0);
let stdinEnded = false;
let server = null;
let socketIdentity = null;

function frame(data) {
  const body = Buffer.from(JSON.stringify(data));
  const header = Buffer.alloc(4);
  header.writeUInt32LE(body.length);
  return Buffer.concat([header, body]);
}

function reply(data) {
  process.stdout.write(frame(data));
}

function sendToExtension(message) {
  if (stdinEnded) return false;
  try {
    process.stdout.write(frame(message));
    return true;
  } catch {
    return false;
  }
}

function finishPending(requestId, response) {
  const entry = pending.get(requestId);
  if (!entry) return;
  pending.delete(requestId);
  clearTimeout(entry.timer);
  entry.resolve(response);
}

function requestExtension(type, timeoutMs) {
  return new Promise(resolve => {
    const requestId = randomUUID();
    const timer = setTimeout(() => {
      finishPending(requestId, {ok: false, error: "timeout"});
    }, timeoutMs);
    pending.set(requestId, {resolve, timer});
    if (!sendToExtension({type, requestId})) {
      finishPending(requestId, {ok: false, error: "bridge_closed"});
    }
  });
}

function checkDirectory() {
  try {
    fs.mkdirSync(directory, {recursive: true, mode: 0o700});
    const info = fs.lstatSync(directory);
    return info.isDirectory() && !info.isSymbolicLink() &&
      info.uid === process.getuid() && (info.mode & 0o077) === 0;
  } catch {
    return false;
  }
}

function writeSocket(socket, data) {
  try {
    const body = frame(data);
    if (body.length > limit + 4) {
      socket.destroy();
      return;
    }
    socket.end(body);
  } catch {
    socket.destroy();
  }
}

function handleBridgeRequest(request) {
  if (!request || typeof request !== "object" || Array.isArray(request) ||
      request.v !== 1 || typeof request.type !== "string") {
    return Promise.resolve({ok: false, error: "invalid_request"});
  }
  if (request.type === "readPage") {
    return requestExtension("readPage", 15000).then(response => {
      if (!response?.ok) {
        return {
          ok: false,
          error: allowedBridgeError(response?.error) ? response.error : "unavailable"
        };
      }
      try {
        return {ok: true, page: validateCoursePage(response.page)};
      } catch {
        return {ok: false, error: "invalid_page"};
      }
    });
  }
  if (request.type === "openCourse") {
    return requestExtension("openCourse", 6000).then(response => {
      if (response?.ok && ["activated", "navigated", "opened"].includes(response.action)) {
        return {ok: true, action: response.action};
      }
      return {
        ok: false,
        error: allowedBridgeError(response?.error) ? response.error : "unavailable"
      };
    });
  }
  return Promise.resolve({ok: false, error: "unsupported"});
}

function handleSocket(socket) {
  let size = null;
  let data = Buffer.alloc(0);
  socket.setTimeout(15000, () => socket.destroy());
  socket.on("error", () => {});
  socket.on("data", chunk => {
    data = Buffer.concat([data, chunk]);
    if (data.length > requestLimit + 4) {
      socket.destroy();
      return;
    }
    if (size === null && data.length >= 4) {
      size = data.readUInt32LE(0);
      if (size < 2 || size > requestLimit) {
        socket.destroy();
        return;
      }
    }
    if (size === null || data.length < size + 4) return;
    if (data.length !== size + 4) {
      socket.destroy();
      return;
    }
    let request;
    try {
      request = JSON.parse(data.subarray(4).toString());
    } catch {
      writeSocket(socket, {ok: false, error: "invalid_request"});
      return;
    }
    handleBridgeRequest(request).then(response => writeSocket(socket, response));
  });
}

function listenBridge() {
  if (stdinEnded || !checkDirectory()) return;
  function bind() {
    if (stdinEnded) return;
    const candidate = net.createServer(handleSocket);
    candidate.on("error", () => {});
    candidate.listen(socketPath, () => {
      try {
        if (stdinEnded) {
          candidate.close();
          try { fs.unlinkSync(socketPath); } catch { /* Already gone. */ }
          return;
        }
        fs.chmodSync(socketPath, 0o600);
        const info = fs.lstatSync(socketPath);
        if (!info.isSocket() || info.uid !== process.getuid() || (info.mode & 0o077) !== 0) {
          candidate.close();
          return;
        }
        socketIdentity = `${info.dev}:${info.ino}`;
        server = candidate;
      } catch {
        try { candidate.close(); } catch { /* Already closed. */ }
      }
    });
  }

  let info;
  try {
    info = fs.lstatSync(socketPath);
  } catch (error) {
    if (error.code === "ENOENT") bind();
    return;
  }
  if (!info.isSocket() || info.uid !== process.getuid() || (info.mode & 0o077) !== 0) return;
  const probe = net.connect({path: socketPath});
  let settled = false;
  const check = alive => {
    if (settled) return;
    settled = true;
    probe.destroy();
    if (alive || stdinEnded) return;
    try { fs.unlinkSync(socketPath); } catch { return; }
    bind();
  };
  probe.setTimeout(250, () => check(false));
  probe.once("connect", () => check(true));
  probe.once("error", () => check(false));
}

function processFrame(body) {
  let message;
  try {
    message = JSON.parse(body.toString());
  } catch {
    reply({ok: false});
    return;
  }
  if (message && typeof message === "object" &&
      typeof message.requestId === "string" &&
      ["page", "openCourse", "pong"].includes(message.type)) {
    finishPending(message.requestId, message);
    return;
  }
  try {
    const count = message.type === "statuses" ? saveStatuses(message.scan)
      : message.type === "agenda"
      ? saveAgenda(message.agenda)
      : saveSnapshot(message.assignments);
    reply({ok: true, count});
  } catch {
    reply({ok: false});
  }
}

function shutdown() {
  stdinEnded = true;
  for (const requestId of [...pending.keys()]) {
    finishPending(requestId, {ok: false, error: "bridge_closed"});
  }
  if (server) {
    const current = server;
    server = null;
    try { current.close(); } catch { /* Already closed. */ }
  }
  if (socketIdentity) {
    try {
      const info = fs.lstatSync(socketPath);
      if (info.isSocket() && `${info.dev}:${info.ino}` === socketIdentity) {
        fs.unlinkSync(socketPath);
      }
    } catch { /* Socket already gone. */ }
    socketIdentity = null;
  }
}

process.stdin.on("data", chunk => {
  buffer = Buffer.concat([buffer, chunk]);
  if (buffer.length > limit * 2 + 8) process.exit(1);
  while (buffer.length >= 4) {
    const size = buffer.readUInt32LE(0);
    if (size < 1 || size > limit) process.exit(1);
    if (buffer.length < size + 4) break;
    const body = buffer.subarray(4, size + 4);
    buffer = buffer.subarray(size + 4);
    processFrame(body);
  }
});

process.stdin.on("end", shutdown);
process.on("SIGTERM", () => { shutdown(); process.exit(0); });
process.on("SIGINT", () => { shutdown(); process.exit(0); });

listenBridge();
