// A single supervised read. Never alter the shared snapshot or its switches.
import { lstatSync, readFileSync, writeFileSync, unlinkSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { createChannel } from './chrome-host.mjs';
import { createLiveRefresher } from './live-provider.mjs';
import { createLiveObservationAdapter } from './live-adapter.mjs';
import { defaultRefresherKillSwitchPath } from './snapshot-publish.mjs';
import { fileURLToPath } from 'node:url';

const dir = join(dirname(fileURLToPath(import.meta.url)), 'supervised');
const marker = join(dir,'refresher.enabled');
const snapshotPath = join(dir,'snapshot.json');
const statusPath = join(dir,'refresh-status.json');
const report = join(dir,'result.json');
const present = path => !!lstatSync(path,{throwIfNoEntry:false});
function allowed() {
  const age = Date.now() - lstatSync(marker).mtimeMs;
  if (age < 0 || age > 180000 || present(defaultRefresherKillSwitchPath) ||
      present(join(dirname(defaultRefresherKillSwitchPath),'snapshot.json.lock'))) throw Error('STOP');
}
async function run() {
  const origin = process.argv[2];
  if (process.getuid() !== 501 || process.env.AEGIS_CRIMSON_READER !== '1' ||
      !/^chrome-extension:\/\/[a-p]{32}\/$/.test(origin) || origin !== process.env.AEGIS_CRIMSON_ORIGIN ||
      [report,snapshotPath,statusPath].some(present)) throw Error('REFUSED');
  allowed();
  let helper, started = false, received = false;
  const channel = createChannel(process.stdin, process.stdout, () => { void helper?.stop(); });
  try {
    const adapter = createLiveObservationAdapter({ capture: async signal => {
      allowed();
      const data = await channel.capture(signal);
      allowed();
      received = data !== null;
      return data;
    } });
    helper = createLiveRefresher({ enabled: true, adapter, snapshotPath });
    helper.start({manual:true});
    started = true;
    const outcome = await helper.tick();
    if (!received || outcome.statusWriteFailed) throw Error('NO_RESPONSE');
    const doc = JSON.parse(readFileSync(snapshotPath, 'utf8'));
    const status = JSON.parse(readFileSync(statusPath, 'utf8'));
    const state = doc.state;
    if (!['DASHBOARD','AUTHENTICATION_REQUIRED','PROVIDER_UNAVAILABLE'].includes(state)) throw Error('BAD_STATE');
    writeFileSync(report, JSON.stringify({state, count:doc.dashboard?.sessions.length ?? null,
      validated:outcome.ok || outcome.reason === state, failures:status.failureCount}),
      {flag:'wx',mode:0o600});
  } finally {
    if (started) for (const path of [marker,snapshotPath,statusPath]) {
      try { unlinkSync(path); } catch (e) { if (e.code !== 'ENOENT') process.exitCode = 1; }
    }
    await helper?.stop();
    channel.close();
  }
}
run().catch(() => { process.exitCode = 1; });
