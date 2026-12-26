import { chmodSync, closeSync, fsyncSync, openSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { snapshotLimits } from './snapshot.mjs';
export const defaultSnapshotPath = '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json';
export const defaultRefresherKillSwitchPath = '/Users/Shared/AEGIS Crimson Snapshot/refresher.disabled';
let tempCounter = 0;
// atomic writer
export function writeAtomicFile(path, text, { maxBytes = snapshotLimits.maxBytes, beforeRename } = {}) {
  if (typeof path !== 'string' || path.length === 0) throw new Error('BAD_OUTPUT_PATH');
  if (typeof text !== 'string') throw new Error('BAD_OUTPUT_TEXT');
  if (!Number.isInteger(maxBytes) || maxBytes <= 0) throw new Error('BAD_OUTPUT_LIMIT');
  if (Buffer.byteLength(text, 'utf8') > maxBytes) throw new Error('TOO_LARGE');
  const temporary = `${path}.tmp-${process.pid}-${tempCounter++}`;
  let created = false;
  let fd = -1;
  try {
    fd = openSync(temporary, 'wx', 0o600);
    created = true;
    writeFileSync(fd, Buffer.from(text, 'utf8'));
    fsyncSync(fd);
    closeSync(fd);
    fd = -1;
    chmodSync(temporary, 0o600);
    execFileSync('/bin/chmod', ['+a', 'user:AEGISaegis allow read', temporary], { stdio: 'ignore' });
    beforeRename?.();
    renameSync(temporary, path);
  } catch (error) {
    if (fd >= 0) closeSync(fd);
    try { if (created) unlinkSync(temporary); } catch { /* temp file may not exist */ }
    throw error;
  }
}
