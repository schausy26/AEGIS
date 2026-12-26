#!/usr/bin/env node
// UID 501 operator-run refresher for the Phase 5.4 read-only provider.
// Needs an explicit opt-in flag, a UID 501 kill switch and an exclusive lock.
// It publishes only validated documents. Logs carry fixed labels and counts.
import { tmpdir } from 'node:os';
import { createMockObservationAdapter } from './live-adapter.mjs';
import { mkdtempSync, rmSync, writeFileSync, existsSync, fstatSync, accessSync, closeSync, constants, fsyncSync, lstatSync, openSync, unlinkSync, writeSync } from 'node:fs';
import { dirname, isAbsolute, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRefreshScheduler } from './scheduler.mjs';
import { lifecyclePolicy } from './snapshot.mjs';
import { defaultSnapshotPath, writeAtomicFile } from './snapshot-publish.mjs';

export const refresherAccountUid = 501;
export const captureTimeoutMs = 5000;
export const statusLimits = Object.freeze({ maxBytes: 4096 });
export const defaultStatusFileName = 'refresh-status.json';

function safeParent(path, uid) {
  if (typeof path !== 'string' || !isAbsolute(path) || path.includes('\0')) return false;
  let dir;
  try { dir = lstatSync(dirname(path)); } catch { return false; }
  return dir.isDirectory() && !dir.isSymbolicLink() && dir.uid === uid && (dir.mode & 0o022) === 0;
}

// The enable marker is mandatory. A disable marker always wins.
export function checkRefreshKillSwitch(path, { uid = process.getuid() } = {}) {
  if (uid !== refresherAccountUid || process.getuid() !== uid) return { ok: false, reason: 'WRONG_ACCOUNT' };
  if (!safeParent(path, uid)) return { ok: false, reason: 'KILL_SWITCH_UNSAFE' };
  try {
    const marker = join(dirname(path), 'refresher.enabled');
    const entry = lstatSync(marker);
    if (!entry.isFile() || entry.uid !== uid || entry.nlink !== 1 ||
        (entry.mode & 0o777) !== 0o600 || entry.size !== 0) {
      return { ok: false, reason: 'KILL_SWITCH_UNSAFE' };
    }
    accessSync(marker, constants.R_OK);
    return { ok: true, active: !!lstatSync(path, { throwIfNoEntry: false }) };
  } catch {
    return { ok: false, reason: 'KILL_SWITCH_UNREADABLE' };
  }
}

/// Exclusive single-instance lock. Refuses an existing path and removes only
/// the same inode on release.
export function acquireRefreshLock(path, { uid = process.getuid() } = {}) {
  if (uid !== refresherAccountUid) return { ok: false, reason: 'WRONG_ACCOUNT' };
  if (!safeParent(path, uid)) return { ok: false, reason: 'LOCK_UNSAFE' };
  let fd, owned;
  try { fd = openSync(path, 'wx', 0o600); } catch (error) {
    return { ok: false, reason: error && error.code === 'EEXIST' ? 'LOCK_HELD' : 'LOCK_FAILED' };
  }
  try {
    owned = fstatSync(fd);
    writeSync(fd, Buffer.from(`${process.pid}\n`, 'utf8'));
    fsyncSync(fd);
    closeSync(fd);
  } catch {
    try { closeSync(fd); } catch { /* closed */ }
    try { if (owned && lstatSync(path).ino === owned.ino) unlinkSync(path); } catch { /* missing */ }
    return { ok: false, reason: 'LOCK_FAILED' };
  }

  let released = false;
  return {
    ok: true,
    release() {
      if (released) return;
      released = true;
      try {
        const current = lstatSync(path);
        if (current.dev === owned.dev && current.ino === owned.ino) unlinkSync(path);
      } catch { /* already gone */ }
    },
  };
}
const isoOrNull = value => {
  if (value === null || value === undefined) return null;
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error('BAD_STATUS');
  return new Date(value).toISOString();
};
/// Bounded status shape with scheduler fields only. No page or student data.
export function buildRefreshStatus(state, status) {
  if (!status || !['NONE', 'CURRENT', 'STALE'].includes(status.status)) throw new Error('BAD_STATUS');
  if (!Number.isInteger(state.failureCount) || state.failureCount < 0) throw new Error('BAD_STATUS');
  return {
    version: 1,
    status: status.status,
    lastAttemptAt: isoOrNull(state.lastAttemptAt),
    lastSuccessAt: isoOrNull(state.lastSuccessAt),
    lastObservedAt: isoOrNull(state.lastObservedAt),
    failureCount: state.failureCount,
    nextDueAt: isoOrNull(state.nextDueAt),
  };
}

export function createLiveRefresher({
  enabled = false,
  adapter,
  snapshotPath = defaultSnapshotPath,
  policy = lifecyclePolicy,
  now = () => Date.now(),
  timeoutMs = captureTimeoutMs,
  uid = process.getuid(),
  log = () => {},
  onStopped = () => {},
} = {}) {
  if (uid !== refresherAccountUid) throw new Error('WRONG_ACCOUNT');
  if (enabled !== true) throw new Error('NOT_ENABLED');
  if (!adapter || typeof adapter.read !== 'function') throw new Error('NO_ADAPTER');
  const statusFile = join(dirname(snapshotPath), defaultStatusFileName);
  if (process.getuid() !== uid || !safeParent(snapshotPath, uid) ||
      snapshotPath !== join(dirname(snapshotPath), 'snapshot.json')) throw new Error('BAD_PATH');
  const killSwitchPath = join(dirname(snapshotPath), 'refresher.disabled');
  const lockFile = `${snapshotPath}.lock`;
  let lock = null;
  let started = false;
  let stopped = false;
  let timer = null;
  let activeTick = null;
  let activeController = null;
  let stopPromise = null;
  const emit = (event, fields = {}) => log(event, fields);
  const switchState = () => checkRefreshKillSwitch(killSwitchPath, { uid });
  let pendingCapture;
  const guardedRead = async signal => {
    const sw = switchState();
    if (!sw.ok || sw.active) throw new Error('KILL_SWITCH');
    if (pendingCapture) throw new Error('BUSY');
    pendingCapture = Promise.resolve(adapter.read(signal)).finally(() => { pendingCapture = null; });
    return pendingCapture;
  };
  function assertEnabled() {
    if (stopped) throw new Error('STOPPED');
    const sw = switchState();
    if (!sw.ok || sw.active) throw new Error('KILL_SWITCH');
  }
  const publish = (document, text) => {
    assertEnabled();
    writeAtomicFile(snapshotPath, text, { beforeRename: assertEnabled });
  };
  const scheduler = createRefreshScheduler({ read: guardedRead, publish, policy, now });
  function writeStatus() {
    try {
      const payload = buildRefreshStatus(scheduler.state, scheduler.status());
      writeAtomicFile(statusFile, JSON.stringify(payload) + '\n', { maxBytes: statusLimits.maxBytes, beforeRename: assertEnabled });
      emit('status_written', { status: payload.status, failureCount: payload.failureCount });
      return true;
    } catch {
      emit('status_write_failed');
      return false;
    }
  }
  async function tick() {
    if (!lock || stopped) {
      return { ok: false, action: 'refused', reason: stopped ? 'STOPPED' : 'NOT_STARTED', state: scheduler.state };
    }
    const sw = switchState();
    if (!sw.ok) {
      emit('refresh_refused', { reason: sw.reason });
      return { ok: false, action: 'refused', reason: sw.reason, state: scheduler.state };
    }
    if (sw.active) {
      emit('kill_switch_active');
      return { ok: false, action: 'refused', reason: 'KILL_SWITCH', state: scheduler.state };
    }
    if (activeTick) {
      emit('refresh_refused', { reason: 'BUSY' });
      return { ok: false, action: 'refused', reason: 'BUSY', state: scheduler.state };
    }
    activeController = new AbortController();
    const controller = activeController;
    const run = scheduler.tickAsync(now(), { signal: controller.signal, timeoutMs }).then(result => {
      if (result.action === 'published') {
        emit('refresh_published', { status: result.status?.status ?? 'NONE' });
      } else if (result.action === 'failure') {
        emit('refresh_failed', { reason: result.reason ?? 'UNKNOWN',
          failureCount: result.state?.failureCount ?? 0 });
      } else if (result.action === 'cancelled') {
        emit('refresh_cancelled');
      } else if (result.action === 'refused') {
        emit('refresh_refused', { reason: result.reason ?? 'UNKNOWN' });
      }
      const after = switchState();
      if (!stopped && after.ok && !after.active && !writeStatus()) {
        return { ...result, ok: false, statusWriteFailed: true };
      }
      return result;
    }).catch(() => ({ ok: false, action: 'failure', reason: 'INTERNAL_ERROR', state: scheduler.state }))
      .finally(() => {
        if (activeTick === run) activeTick = null;
        if (activeController === controller) activeController = null;
      });
    activeTick = run;
    return run;
  }
  function schedule(delay) {
    if (stopped || !started) return;
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => { timer = null; void runLoop(); }, Math.max(1, Math.trunc(delay)));
  }
  async function runLoop() {
    if (stopped) return;
    const sw = switchState();
    if (!sw.ok || sw.active) {
      await stop({ reason: sw.ok ? 'KILL_SWITCH' : sw.reason });
      return;
    }
    const result = await tick();
    if (stopped) return;
    if (result.reason === 'INTERNAL_ERROR' || result.statusWriteFailed) {
      await stop();
      return;
    }
    const after = switchState();
    if (!after.ok || after.active) {
      await stop({ reason: after.ok ? 'KILL_SWITCH' : after.reason });
      return;
    }
    const at = now();
    const delay = typeof at === 'number' && Number.isFinite(at)
      ? scheduler.nextDueAt() - at : policy.refreshIntervalMs;
    schedule(Number.isFinite(delay) ? delay : policy.refreshIntervalMs);
  }

  let monitor;
  const onSignal = () => { void stop(); };
  function start({ manual = false } = {}) {
    if (started || stopped) throw new Error('INVALID_LIFECYCLE');
    const sw = switchState();
    if (!sw.ok || sw.active) throw new Error('KILL_SWITCH');
    const acquired = acquireRefreshLock(lockFile, { uid });
    if (!acquired.ok) throw new Error(acquired.reason);
    lock = acquired;
    started = true;
    process.on('SIGINT', onSignal);
    process.on('SIGTERM', onSignal);
    monitor = setInterval(() => {
      const gate = switchState();
      if (!gate.ok || gate.active) void stop();
    }, 100);
    if (!manual) schedule(0);
  }
  function stop() {
    if (stopPromise) return stopPromise;
    stopped = true;
    clearTimeout(timer);
    clearInterval(monitor);
    stopPromise = Promise.resolve(activeTick).finally(() => {
      process.off('SIGINT', onSignal);
      process.off('SIGTERM', onSignal);
      lock?.release();
      lock = null;
      onStopped();
    });
    activeController?.abort();
    return stopPromise;
  }
  return Object.freeze({ start, stop, tick, get running() { return started && !stopped; } });
}

// No live browser backend has been approved. Exercise the actual lifecycle
// only with synthetic observations in a disposable directory.
async function main() {
  if (process.argv.slice(2).join(' ') !== '--enable --offline-check' ||
      process.getuid() !== refresherAccountUid) throw new Error('REFUSED');
  const dir = mkdtempSync(join(tmpdir(), 'crimson-check-'));
  let helper;
  try {
    writeFileSync(join(dir, 'refresher.enabled'), '', { mode: 0o600 });
    helper = createLiveRefresher({
      enabled: true, snapshotPath: join(dir, 'snapshot.json'),
      adapter: createMockObservationAdapter({ captures: [{ result: 'login' }] }),
    });
    helper.start({ manual: true });
    const result = await helper.tick();
    if (result.statusWriteFailed || result.reason !== 'AUTHENTICATION_REQUIRED' ||
        !existsSync(join(dir, defaultStatusFileName))) throw new Error('CHECK_FAILED');
    console.log('offline_check_passed');
  } finally {
    await helper?.stop();
    rmSync(dir, { recursive: true, force: true });
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(() => { console.error('refresh_refused'); process.exitCode = 1; });
}
