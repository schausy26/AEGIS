# Phase 4.0C — supervised deployment preparation

Status: deployment preflight only. Nothing in this phase created the real
exchange directory, changed real permissions, installed or launched the
candidate under UID 502, granted macOS permissions, stopped Fixed Ping, sent
Messages, accessed Crimson Hub, registered a launchd job or deployed anything.
Live portal content and live iMessage delivery remain unverified.

Base checkpoint: `dc41e24` on `feat/crimson-imessage-lookup`. See
`PHASE_4_0B.md` for the assembled candidate and offline qualification evidence.

## 1. Capture preparation

### Snapshot contract

Use the fixed path `/Users/Shared/AEGIS Crimson Snapshot/snapshot.json`.
`snapshot-export.mjs` reads one manual input JSON object from stdin, fills
`version`, `state` and `observedAt` when omitted, validates with the same
module the listener uses, and writes the snapshot atomically.

Top-level fields:

| Field | Required | Rule |
| --- | --- | --- |
| `version` | Required in a full document; export supplies `1` | Integer `1` only. |
| `state` | Required in a full document; export supplies `DASHBOARD` | `DASHBOARD`, `AUTHENTICATION_REQUIRED` or `PROVIDER_UNAVAILABLE`. The last two carry no `observedAt` or `dashboard`. |
| `observedAt` | Required for `DASHBOARD`; export supplies current host UTC if omitted | Strict ISO 8601 with `Z` or `±HH:MM`, optional 1–3 fractional digits, at most 40 characters. Use the time you actually read the dashboard. More than 60 seconds ahead of the listener clock is refused; older than 5 minutes is stale at lookup. |
| `dashboard` | Required for `DASHBOARD` | Object with only `dateLabel`, `sessions` and optional `empty`. |

`dashboard` fields:

| Field | Required | Rule |
| --- | --- | --- |
| `dateLabel` | Yes | String, at most 40 characters, exact pattern `Weekday Mon D` or `Weekday Mon D, YYYY` (for example `Wed Dec 16` or `Wed Dec 16, 2026`). Weekday and calendar date must agree. The date resolves in `America/Chicago`. Without a year, the date must be within 183 days of the observation date. Use the selected date tab text exactly. |
| `sessions` | Yes | Array of 0–300 session objects. |
| `empty` | Only for a confirmed empty date | If present, must be `true`. An empty `sessions` array requires `"empty": true`. |

Session fields:

| Field | Required | Rule |
| --- | --- | --- |
| `title` | Yes | String, 1–250 characters. No control characters and no `<|` or `|>`. |
| `teacher` | Yes | String, 1–120 characters. Same text rules. |
| `room` | No | String up to 60 characters, or `null`. Omit or use `null` when no room is displayed. Do not infer a room. |
| `availability` | Yes | One of `OPEN`, `FULL`, `UNAVAILABLE`, `UNKNOWN`. |
| `spotsRemaining` | No | Integer `0`–`99999`, or `null`. Omit or use `null` when no count is displayed. `OPEN` cannot have `0`; `FULL`, `UNAVAILABLE` and `UNKNOWN` cannot have a positive count. |

Hard bounds: at most 300 sessions; raw file at most 262,144 UTF-8 bytes; export
input at most 1,048,576 bytes. Unknown keys are refused at the top level, in
`dashboard` and, by `snapshot-export.mjs`, inside session objects.

### Exact manual capture template

This is valid input for `snapshot-export.mjs` as written. Replace every value
with the text actually displayed during the approved capture. `version`,
`state` and `observedAt` are omitted here; the exporter adds them and stamps the
current UTC time. If more than a few seconds pass between reading and exporting,
add `"observedAt": "<actual UTC time>"` at the top level.

```json
{
  "dashboard": {
    "dateLabel": "Wed Dec 16",
    "sessions": [
      {
        "title": "Math Help",
        "teacher": "Grace Example",
        "room": "F12",
        "availability": "OPEN",
        "spotsRemaining": 7
      }
    ]
  }
}
```

Empty confirmed date:

```json
{
  "dashboard": {
    "dateLabel": "Fri Dec 11",
    "sessions": [],
    "empty": true
  }
}
```

Non-dashboard states (no data fields):

```json
{"state": "AUTHENTICATION_REQUIRED"}
```

```json
{"state": "PROVIDER_UNAVAILABLE"}
```

#### Undated unavailable portal state (Phase 4.1; superseded by Phase 5 expiry)

> Phase 5 update: `snapshot-export.mjs` now stamps `observedAt` on every
> non-dashboard state, and dated unavailable states expire after five minutes
> to `STALE`. Existing undated documents are still accepted, but the listener
> substitutes the checked file modification time so they expire automatically.
> Prefer the dated exporter output from `PHASE_5.md`.

When the authenticated dashboard displays only “Crimson Hour Sessions not ready
or available” with no date tabs and no session rows, use the existing undated
`PROVIDER_UNAVAILABLE` state. Do not use `DASHBOARD` or `"empty": true`: no date
or confirmed empty date was observed. Do not use `AUTHENTICATION_REQUIRED`: the
operator was signed in.

Exporter input:

```json
{"state":"PROVIDER_UNAVAILABLE"}
```

Expected exporter output (45 bytes plus newline):

```json
{"version":1,"state":"PROVIDER_UNAVAILABLE"}
```

- No `observedAt` is allowed on this state, so the five-minute stale check does
  not apply. Replace or remove the snapshot after the demonstration or when the
  portal state changes.
- Structured and natural-language lookups both reply
  `CRIMSON snapshot: provider unavailable` with no date, rows or counts.
- The installed candidate already supports this state. No rebuild, re-sign or
  new macOS permission grant is needed.

Export and test the real observed state as UID 501:

```sh
[ "$(/usr/bin/id -u)" = 501 ] || { echo 'Run as UID 501'; exit 1; }
cd '/Users/exampleuser/Projects/AEGIS/aegis-command-center/.build/crimson-imessage'
printf '%s\n' '{"state":"PROVIDER_UNAVAILABLE"}' \
  | /usr/local/bin/node native/crimson-hour/snapshot-export.mjs --stdout
printf '%s\n' '{"state":"PROVIDER_UNAVAILABLE"}' \
  | /usr/local/bin/node native/crimson-hour/snapshot-export.mjs \
      --output '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
/usr/bin/stat -f '%u:%Lp:%l:%z %N' \
  '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
/bin/ls -le '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
```

Expected: stdout prints `{"version":1,"state":"PROVIDER_UNAVAILABLE"}` and
exits 0; export prints `CAPTURED observedAt=n/a` and exits 0; stat shows
`501:600:1:45`; ACL is `user:AEGISaegis allow read`.

Check the UID 502 read path, then exercise the same pinned validator and bridge
mode the installed listener uses (UID 501; module hashes equal the installed
bundle pins in Section 3):

```sh
/usr/local/bin/node --input-type=module - <<'JS'
import fs from 'node:fs';
import { snapshotFromDocument, evaluateSnapshot } from './native/crimson-hour/snapshot.mjs';
const path = '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json';
const doc = JSON.parse(fs.readFileSync(path, 'utf8'));
const now = new Date().toISOString();
const validation = snapshotFromDocument(doc, now);
if (!validation.ok) { console.error('INVALID', validation.reason); process.exit(1); }
console.log('VALID state=' + validation.snapshot.state);
const result = evaluateSnapshot(doc, { clock: now, request: { date: '2026-12-16' } });
console.log(JSON.stringify(result));
if (result.kind !== 'PROVIDER_UNAVAILABLE' || result.sessions.length !== 0 ||
    result.displayedDate !== null || result.observedAt !== null) process.exit(1);
JS
/usr/local/bin/node --input-type=module - <<'JS' \
  | /usr/local/bin/node native/crimson-hour/bridge.mjs --snapshot
import fs from 'node:fs';
const snapshot = JSON.parse(fs.readFileSync(
  '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json', 'utf8'));
process.stdout.write(JSON.stringify({ date: '2026-12-16',
  clock: new Date().toISOString(), snapshot }));
JS
```

Expected: `VALID state=PROVIDER_UNAVAILABLE`; evaluate output with
`kind: "PROVIDER_UNAVAILABLE"`, `displayedDate: null`, `observedAt: null` and
empty sessions; bridge output `{"ok":true,"result":{"kind":"PROVIDER_UNAVAILABLE","displayedDate":null,"observedAt":null,"sessions":[],"total":0,"page":1,"totalPages":0}}`.

### Synthetic full example

All names and rows below are fictional and match the verified fixture style.
Do not use this timestamp for the live demonstration; recapture fresh data.

```json
{
  "version": 1,
  "state": "DASHBOARD",
  "observedAt": "2026-12-16T15:00:00.000Z",
  "dashboard": {
    "dateLabel": "Wed Dec 16",
    "sessions": [
      {
        "title": "Math Help",
        "teacher": "Grace Example",
        "room": "F12",
        "availability": "OPEN",
        "spotsRemaining": 7
      },
      {
        "title": "Quiet Study",
        "teacher": "Grace Example",
        "room": null,
        "availability": "OPEN",
        "spotsRemaining": null
      },
      {
        "title": "Math Help",
        "teacher": "Rider Example",
        "availability": "FULL",
        "spotsRemaining": 0
      },
      {
        "title": "Retake",
        "teacher": "Smith Example",
        "room": "B2",
        "availability": "UNAVAILABLE",
        "spotsRemaining": null
      },
      {
        "title": "Study Hall",
        "teacher": "Lee Example",
        "availability": "UNKNOWN",
        "spotsRemaining": null
      }
    ]
  }
}
```

### Extracting the dashboard manually

Do this only inside the approved capture window and allowed date range. Use a
normal browser signed in manually as UID 501. Do not give AEGIS credentials or
cookies, do not install browser automation, and do not script the browser.

1. Sign in to Crimson Hub manually and wait for the dashboard heading
   “Welcome to Crimson Hour”.
2. Select one date tab within the approved range. Copy the selected tab text
   exactly into `dateLabel`. Confirm the weekday matches the calendar date.
   If the tab uses a different format, stop; the listener will not accept it.
3. For each displayed session row, record only displayed fields:
   - `title`: the session title link text.
   - `teacher`: the teacher name displayed on the row.
   - `room`: the displayed room, or omit/`null` if none is shown.
   - `availability`: use the displayed control or status:
     - enabled **Sign-Up** button → `OPEN`;
     - **Session full** → `FULL`;
     - **Session unavailable**, **Sign-up closed** or
       **Registration closed** → `UNAVAILABLE`;
     - no clear status or unrecognized wording → `UNKNOWN`, and do not guess
       a spot count.
   - `spotsRemaining`: the integer shown after “Spots remaining:”. Omit/`null`
     if absent. If the count is `0`, do not use `OPEN`.
4. If the page explicitly says no sessions for the selected date, use an empty
   `sessions` array with `"empty": true`. An unobserved date is never zero
   sessions.
5. Do not add notes, URLs, student data, cookies, tokens, paths or extra keys.
6. If the page is signed out or the session expired, stop and sign in again.
   Do not capture a partial dashboard.

### Validation and export commands (UID 501)

Run from the repository root as UID 501. This example creates a private
temporary input file. Replace the synthetic contents with the real capture.

```sh
[ "$(/usr/bin/id -u)" = 501 ] || { echo 'Run as UID 501'; exit 1; }
cd '/Users/exampleuser/Projects/AEGIS/aegis-command-center/.build/crimson-imessage'
umask 077
capture=$(/usr/bin/mktemp /private/tmp/crimson-capture.XXXXXX)
/bin/chmod 600 "$capture"
cat > "$capture" <<'JSON'
{
  "dashboard": {
    "dateLabel": "Wed Dec 16",
    "sessions": [
      {
        "title": "Math Help",
        "teacher": "Grace Example",
        "room": "F12",
        "availability": "OPEN",
        "spotsRemaining": 7
      }
    ]
  }
}
JSON
```

Validate without writing. Expected: one line of JSON on stdout, exit status 0.

```sh
/usr/local/bin/node native/crimson-hour/snapshot-export.mjs --stdout < "$capture"
echo "VALIDATE_EXIT=$?"
```

Refusals write `refused: <REASON>` to stderr. Invalid or oversized JSON writes
`refused: invalid or oversized JSON input` and exits 2. Contract refusals exit
1. Common reasons include `UNKNOWN_KEY`, `BAD_DATE_LABEL`, `BAD_DASHBOARD`,
`BAD_SESSIONS`, `TOO_MANY_SESSIONS`, `UNCONFIRMED_EMPTY`, `FUTURE`,
`INVALID_SESSION_TEXT`, `INVALID_AVAILABILITY`, `INVALID_SPOTS`,
`CONFLICTING_AVAILABILITY`, `INVALID_ROOM` and `BAD_TIMESTAMP`.

Export atomically to the fixed path. The directory must already exist. Expected:
`CAPTURED observedAt=<UTC timestamp>` and exit status 0.

```sh
/usr/local/bin/node native/crimson-hour/snapshot-export.mjs \
  --output '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json' < "$capture"
echo "EXPORT_EXIT=$?"
```

Check the written file and freshness. Expected: `VALID observedAt=... sessions=N fresh=true`
and exit status 0. If `fresh=false`, recapture; do not edit the file in place.

```sh
/usr/bin/stat -f '%u:%Lp:%l:%z %N' \
  '/Users/Shared/AEGIS Crimson Snapshot' \
  '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
/bin/ls -le \
  '/Users/Shared/AEGIS Crimson Snapshot' \
  '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
/usr/local/bin/node --input-type=module - <<'JS'
import fs from 'node:fs';
import { snapshotFromDocument, isFresh } from './native/crimson-hour/snapshot.mjs';
const path = '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json';
const doc = JSON.parse(fs.readFileSync(path, 'utf8'));
const now = new Date().toISOString();
const check = snapshotFromDocument(doc, now);
if (!check.ok) { console.error('INVALID', check.reason); process.exit(1); }
const fresh = isFresh(check.snapshot.observedAt, now);
console.log('VALID', 'observedAt=' + check.snapshot.observedAt,
  'sessions=' + check.snapshot.raw.sessions.length, 'fresh=' + fresh);
if (!fresh) process.exit(1);
JS
```

Remove only the temporary capture after the snapshot is verified:

```sh
/bin/rm -f -- "$capture"
```

No browser automation, credentials, cookies or extra dependencies are needed.
The tool reads stdin and writes one JSON file only.

### Capture-tool correction in this phase

`native/crimson-hour/snapshot-export.mjs` now:

- refuses unknown keys inside session rows with `UNKNOWN_KEY` instead of
  copying fields such as notes or tokens into the snapshot;
- refuses a `dateLabel` whose weekday or calendar date does not resolve for
  `observedAt`, with `BAD_DATE_LABEL`, instead of writing a snapshot that every
  lookup would later reject;
- emits the validated, normalized shape only, with canonical UTC `observedAt`
  and the reviewed top-level, dashboard and session fields.

`native/crimson-hour/test/snapshot-export.test.mjs` adds two tests for these
cases. The listener's pinned modules and the staged candidate are unchanged.

## 2. Cross-account exchange preflight

Observed on December 16, 2026:

- `/Users/Shared` is `root:wheel`, mode `1777` (sticky).
- `/Users/Shared/AEGIS Crimson Snapshot` does not exist.
- `/Users/AEGISaegis/Library` is mode `0700` owned by UID 502. UID 501 cannot
  create or maintain an entry there without weakening account isolation.
- `/Users/AEGISaegis` is mode `0750` owned by UID 502 and
  `/Users/AEGISaegis/Applications` is mode `0700` owned by UID 502.

### Validator result for the proposed layout

`CrimsonSnapshotReader` checks:

- the file opens with `O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK`;
- file is a regular file, owned by UID 501, mode has no group/world write bit,
  link count is 1, size is between 1 and 262,144 bytes;
- the direct parent directory is owned by UID 501 and mode has no group/world
  write bit;
- modification time, size and path device/inode do not change during the read;
- parsed JSON is an object; schema checks then run in `snapshot.mjs`.

The validator does not reject or inspect ACL entries. The proposed ACLs do not
change the mode bits: directory stays `0700` with `user:AEGISaegis allow search`;
file stays `0600` with `user:AEGISaegis allow read`. Therefore the validator
accepts the intended layout.

Verified in a temporary directory under `/tmp` with the exact modes and ACLs:
`snapshot-export.mjs` produced mode `0700`/`0600` with the two ACL entries, and
the compiled `CrimsonSnapshotReader.document` read and returned the document.
This verification did not use the real exchange directory or UID 502.

Atomic replacement works as follows: `snapshot-export.mjs` creates
`snapshot.json.tmp-<pid>` in the same directory with `O_EXCL` and mode `0600`,
writes, fsyncs, closes, sets mode `0600`, adds
`user:AEGISaegis allow read` to that temporary file, then renames it over
`snapshot.json`. UID 502 has search but not list permission on the directory, so
it cannot list or replace the temporary file. A reader either sees the old
complete file or the new complete file; a rename during an open read is rejected
as changed during read.

### Directory setup and verification commands

Run as UID 501 only when approved. Do not run during this phase.

```sh
[ "$(/usr/bin/id -u)" = 501 ] || { echo 'Run as UID 501'; exit 1; }
snap_dir='/Users/Shared/AEGIS Crimson Snapshot'
[ ! -e "$snap_dir" ] && [ ! -L "$snap_dir" ] || {
  echo 'REFUSE: exchange path already exists'; exit 1;
}
/bin/mkdir -m 700 "$snap_dir"
/bin/chmod +a 'user:AEGISaegis allow search' "$snap_dir"
/bin/ls -lde /Users/Shared "$snap_dir"
/usr/bin/stat -f '%Su %u:%g %Sp %Lp %N' "$snap_dir"
```

Expected: `/Users/Shared` root:wheel `drwxrwxrwt`; exchange directory owner
`exampleuser` (UID 501), mode `700`, one ACL entry
`user:AEGISaegis allow search`, no other ACL entries.

Verify as UID 502. Directory listing is intentionally denied; `stat` and `ls -lde`
on the directory metadata must succeed. If listing fails, do not broaden
permissions without review.

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
snap_dir='/Users/Shared/AEGIS Crimson Snapshot'
[ -d "$snap_dir" ] && [ ! -L "$snap_dir" ] || { echo 'DIR_MISSING'; exit 1; }
[ "$(/usr/bin/stat -f '%u:%Lp' "$snap_dir")" = '501:700' ] && echo DIR_OK
/bin/ls -lde "$snap_dir"
```

## 3. Deployment preparation

### Protected application location

Use `/Users/AEGISaegis/Applications/AEGIS Conversation Pilot.app` (UID 502's
home). At inspection: home is `0750` owned by UID 502; `Applications` exists,
is `0700` and owned by UID 502. UID 501 cannot write there. `/Applications` is
`root:admin` mode `0775`; UID 502 is not in the `admin` group, so installing
there would need elevation. Existing `/Applications/AEGIS Fixed Ping.app` must
not be modified.

Do not launch the candidate from `/Users/Shared/AEGIS-phase25.H2WzRPBB`: that
staging directory and app are owned by UID 501. UID 501 can replace the staged
executable. Copy the app once into the UID 502-owned location and verify it
there. UID 501 cannot replace files in that home while UID 502 owns the parent
chain and no ACL grants UID 501 write access.

### Staged candidate identity

From the existing staged candidate:

- Staging app: `/Users/Shared/AEGIS-phase25.H2WzRPBB/AEGIS Conversation Pilot.app`
- Bundle identifier: `com.aegis.phase25.pilot.H2WzRPBB`
- Ad hoc CDHash: `65dace1c3cb29b6a363cc0ab5a5e2723d70e4bd3`
- Designated requirement: `cdhash H"65dace1c3cb29b6a363cc0ab5a5e2723d70e4bd3"`
- Signature: `adhoc`, `TeamIdentifier=not set`, no entitlements, no Hardened
  Runtime.
- `codesign --verify --deep --strict` passed.
- Bundled module SHA-256 values match the compiled pins:
  - `bridge.mjs`: `d5cb1ed98e940a2bad475cdf59dbfeed0be712942a1ca03cf0ec89a030fcedf8`
  - `dashboard.mjs`: `5e7aa75b317adc0101cc338c4bd61cf93526bb63b0bb371e3c4e3b26e2ed98ae`
  - `fixture.mjs`: `d3b1edeb8f13da8cc582ed3c5427426c2f26b247630db96e8d5268760002beaa`
  - `sessions.mjs`: `622709bb7770da8796734f2d3e2eaec09417b9451db309aaad21a29e69276225`
  - `snapshot.mjs`: `1031c23f08dd3e8f5db4afd5a2be099e18f7301bee04fd7ab44283a1ce43cafb`
- `/usr/local/bin/node` is `root:wheel`, mode `0755`; `/usr/local`, `/usr/local/bin`,
  `/Users` and `/` are root-owned and not group/world writable. The listener
  rechecks this chain at module staging.

### Is the ad hoc signature sufficient?

For one supervised local demonstration of this exact build, yes: the signature
protects bundle integrity, strict verification passes, and the exact CDHash can
be pinned on the command line and checked before launch. It is not a durable
identity. There is no Developer ID, notarization or provisioning profile.
macOS privacy grants (Full Disk Access and Automation) apply to the exact app
path/identity; a rebuilt app with a new CDHash or bundle identifier needs a new
review and new grants. Do not replace the app in place under an existing grant.
For distribution, notarized deployment or long-term unattended use, use a
stable signed identity in a separate approved step.

### Reciprocal identity configuration

The candidate listener has no reciprocal IPC peer. `PilotCrimson` runs in-process
and calls the bundled modules through `/usr/local/bin/node`. The `server` and
`guardian` executables built by `stage.sh` are not contacted or launched by
`PilotApp`, and the generated stage launchd plist supervises only that unused
server. Do not start `server`, `guardian` or that plist.

The effective integrity configuration is therefore:

- installed app path owned by UID 502 under a non-UID-501-writable parent chain;
- exact bundle identifier and designated CDHash above;
- the five compiled module SHA-256 pins in `CrimsonBridgePins`, read from the
  signed bundle and copied into a private UID 502 directory at runtime;
- root-owned, non-writable `/usr/local/bin/node` and ancestor chain;
- UID 502 account check, existing sender configuration, protected replay state,
  shared listener lock and fixed reply helper.

The staged server CDHash `9d05247657454865f463ceac47ef4754fdd553f6` and
guardian CDHash `9a27fc8903bbff2c8bb2cef31366030dcc0916c4` are build artifacts,
not active peers for this route. Do not weaken or remove checks.

### Required macOS permissions

Under UID 502, granted only after separate approval:

- **Full Disk Access** for the exact installed candidate app path, so the app
  can read `~/Library/Messages/chat.db` read-only. Do not grant it to Terminal,
  shell scripts or Node.
- **Automation** permission for the candidate app to control Messages. The
  no-send preflight prompts for this and checks account eligibility.
- Messages signed in on the AEGISaegis account with exactly one enabled,
  connected iMessage account.

No root, `sudo`, network access or browser automation is required.

### Preventing competing listeners and preserving rollback

Fixed Ping, the Python fallback and the candidate share
`/Users/AEGISaegis/Library/AEGIS Ping Bridge/listener.lock` with a nonblocking
exclusive `flock`, plus the same replay ledger. Only one may own the lock. A
second listener refuses to start. Use the app UI (Command–Q) to stop Fixed Ping;
do not kill processes or delete state.

The existing native Fixed Ping app at `/Applications/AEGIS Fixed Ping.app` has
bundle identifier `com.aegis.messaging.fixed-ping-login.dev` and CDHash
`18ab3e0063c642b7a02989b93c4329cbe004cc9e`; strict verification passed. Leave
its Open at Login entry, sender configuration, lock, replay ledger and Python
fallback untouched. The legacy Python LaunchAgent stays disabled. No LaunchAgent
or login item is registered for the candidate.

## 4. First live demonstration runbook

Do the one-time preparation in Step 1 and the pre-window parts of Step 5 before
the timed window. The snapshot is stale after 5 minutes. If more than about
4 minutes pass after export, repeat Steps 2–4 immediately before Step 7.

Some commands use UID 501 and some use UID 502. Run each block in the stated
account. Stop on any unexpected output.

### Step 1 — Snapshot exchange directory setup (UID 501, once)

Run the directory setup and verification commands from Section 2 as UID 501,
then the directory check as UID 502.

Expected evidence: directory owned by UID 501, mode `0700`, ACL
`user:AEGISaegis allow search`, no other ACL. UID 502 `stat` reports `501:700`
and prints `DIR_OK`.

Failure conditions: path already exists, symlink, wrong owner, group/world write
bit, extra ACL, or UID 502 cannot traverse. Stop and review; do not broaden
permissions.

### Step 2 — Manual Crimson Hub capture (UID 501, timed)

Inside the approved window, follow Section 1 in a normal manual browser session.
Create the private capture file with the exact template, replacing values with
displayed data. Do not put credentials, cookies, notes or extra fields in it.

Expected evidence: one private capture file containing only the selected date
label and displayed rows.

Failure conditions: signed-out page, unexpected dashboard format, unclear row
status, missing title/teacher, wrong weekday, or anything that looks like a
credential or extra field. Stop and recapture; never guess availability.

### Step 3 — Snapshot validation and export (UID 501, timed)

Run the validate, export, stat/ACL and freshness blocks from Section 1.

Expected evidence:

- validate prints one JSON line; `VALIDATE_EXIT=0`;
- export prints `CAPTURED observedAt=...`; `EXPORT_EXIT=0`;
- directory `501:700`; snapshot `501:600:1:<size <= 262144>`;
- ACL entries exactly `user:AEGISaegis allow search` on the directory and
  `user:AEGISaegis allow read` on the file;
- freshness check prints `VALID ... fresh=true`.

Failure conditions: any `refused:` line, nonzero exit, wrong owner/mode/ACL,
multiple links, size out of bounds, or `fresh=false`. Stop; do not edit the
snapshot by hand.

### Step 4 — UID 502 read-access verification (UID 502, timed)

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
snap='/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
[ -f "$snap" ] && [ ! -L "$snap" ] || { echo 'SNAPSHOT_MISSING'; exit 1; }
/usr/bin/stat -f '%u:%Lp:%l:%z' "$snap"
/bin/ls -lde "$snap" '/Users/Shared/AEGIS Crimson Snapshot'
/usr/bin/head -c 1 "$snap" >/dev/null && echo SNAPSHOT_READ_OK
```

Expected evidence: `501:600:1:<size>`; ACL `user:AEGISaegis allow read`; output
`SNAPSHOT_READ_OK`, exit 0.

Failure conditions: permission denied, symlink, wrong owner/mode/nlink, or
missing file. Stop. Fix only the intended ACL with UID 501; never make the
snapshot world-readable.

### Step 5 — Signed application installation, verification and preflight (UID 502, once)

This step should be done before the timed capture window.

Install a fresh copy into UID 502's protected home. Refuse to overwrite a
previous candidate.

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
stage='/Users/Shared/AEGIS-phase25.H2WzRPBB/AEGIS Conversation Pilot.app'
app="$HOME/Applications/AEGIS Conversation Pilot.app"
[ -d "$stage" ] && [ ! -L "$stage" ] || { echo 'STAGED_APP_MISSING'; exit 1; }
[ -d "$HOME/Applications" ] || { echo 'APPLICATIONS_DIR_MISSING'; exit 1; }
[ ! -e "$app" ] && [ ! -L "$app" ] || {
  echo 'REFUSE: installed app path already exists'; exit 1;
}
/usr/bin/ditto "$stage" "$app"
/bin/chmod -R go-w "$app"
/usr/bin/codesign --verify --deep --strict --arch arm64 \
  -R '=identifier "com.aegis.phase25.pilot.H2WzRPBB" and cdhash H"65dace1c3cb29b6a363cc0ab5a5e2723d70e4bd3"' \
  "$app" && echo SIGNATURE_OK
/usr/bin/codesign -dv --verbose=4 "$app" 2>&1 \
  | /usr/bin/grep -E '^(Identifier|CDHash|Signature|TeamIdentifier)='
for p in /Users/AEGISaegis "$HOME/Applications" "$app" \
  "$app/Contents/MacOS/AEGISMessaging" \
  "$app/Contents/Resources/crimson-hour"; do
  /bin/ls -lde "$p"
done
( cd "$app/Contents/Resources/crimson-hour" && \
  /usr/bin/shasum -a 256 bridge.mjs dashboard.mjs fixture.mjs sessions.mjs snapshot.mjs )
/usr/bin/stat -f '%Su %u:%g %Sp %Lp %N' \
  /usr/local/bin/node /usr/local/bin /usr/local
```

Expected evidence:

- all copied objects owned by UID 502; parent chain not writable by group or
  others and no ACL gives UID 501 write access;
- `SIGNATURE_OK`;
- `Identifier=com.aegis.phase25.pilot.H2WzRPBB`;
- `CDHash=65dace1c3cb29b6a363cc0ab5a5e2723d70e4bd3`; `Signature=adhoc`;
- five module hashes equal the pins in Section 3;
- Node and ancestor directories root-owned, mode `0755`.

Failure conditions: any ownership/ACL/write-access mismatch, signature or hash
mismatch, or missing module. Stop; remove only the copied app after review and
do not run it.

Grant Full Disk Access to `$HOME/Applications/AEGIS Conversation Pilot.app` in
System Settings using the **+** picker. Do not grant access to Terminal. Run the
no-send preflight:

```sh
app="$HOME/Applications/AEGIS Conversation Pilot.app"
/usr/bin/open -n "$app" --args --preflight-only
```

Choose **Run preflight**, allow Messages when prompted, and require:

```text
Messages schema: PASS
Messages Automation: PASS
Eligible iMessage account: PASS
```

Expected evidence: all three lines `PASS`; System Settings shows Automation for
the candidate with Messages enabled.

Failure conditions: any failed line, wrong account, zero or multiple eligible
iMessage accounts, or wrong-account/window message. Stop and leave Fixed Ping
unchanged.

Create the kill switch now so any accidental launch stays disabled:

```sh
runtime="$HOME/Library/AEGIS Ping Runtime"
kill="$runtime/crimson-snapshot.disabled"
[ -d "$runtime" ] || { echo 'RUNTIME_DIR_MISSING'; exit 1; }
(umask 077; : > "$kill")
[ -f "$kill" ] && echo KILL_SWITCH_ON
```

Expected evidence: `KILL_SWITCH_ON`. Failure condition: cannot create file in
runtime directory; stop.

### Step 6 — Fixed Ping coordination (UID 502, timed)

Check the shared listener lock. If a normal Fixed Ping listener owns it, quit
Fixed Ping from its menu with Command–Q. Do not kill it or alter its files.

```sh
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
```

Expected evidence after quitting Fixed Ping: no output rows and no errors or
warnings. If output shows a PID, identify it:

```sh
pid=$(/usr/sbin/lsof -ti -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock")
[ -n "$pid" ] && /bin/ps -p "$pid" -o pid=,uid=,comm=
```

Failure conditions: lock still held, unknown holder, or warning on the lock
path. Do not start the candidate until the lock is free.

### Step 7 — Candidate startup (UID 502, timed)

Confirm the snapshot is still fresh (`fresh=true` from Step 3; recapture if
needed). Remove the kill switch immediately before startup and launch the
candidate with the flag only for this process. A log file is created under the
UID 502 home.

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
app="$HOME/Applications/AEGIS Conversation Pilot.app"
runtime="$HOME/Library/AEGIS Ping Runtime"
kill="$runtime/crimson-snapshot.disabled"
log="$HOME/Library/Logs/AEGIS-crimson-demo.log"
[ -d "$HOME/Library/Logs" ] || { echo 'LOGS_DIR_MISSING'; exit 1; }
[ ! -e "$log" ] || { echo 'REFUSE: log already exists; choose a new path'; exit 1; }
(umask 077; : > "$log")
/bin/chmod 600 "$log"
/bin/rm -f "$kill"
[ ! -e "$kill" ] && echo KILL_SWITCH_ABSENT
/usr/bin/open -n --env AEGIS_CRIMSON_SNAPSHOT=1 \
  --stdout "$log" --stderr "$log" \
  "$app" --args --enable-conversation
```

In the app: choose **Run preflight**, wait for three `PASS` results, then choose
**Start pilot**. Wait up to 10 seconds, then check the log and lock.

```sh
for n in 1 2 3 4 5 6 7 8 9 10; do
  /usr/bin/grep -qx 'phase25 stage=app_listener result=READY' "$log" && break
  /bin/sleep 1
done
/usr/bin/grep -E '^phase25 stage=(app_listener|route) result=' "$log" || true
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
pid=$(/usr/sbin/lsof -ti -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock")
[ -n "$pid" ] && /bin/ps -p "$pid" -o pid=,uid=,comm=
```

Expected evidence: `KILL_SWITCH_ABSENT`; log contains
`phase25 stage=app_listener result=READY`; exactly one lock holder; its PID is
owned by UID 502 and its path is
`/Users/AEGISaegis/Applications/AEGIS Conversation Pilot.app/Contents/MacOS/AEGISMessaging`.

Failure conditions: startup refused, no READY line, two lock holders, wrong
process, or any `deliveryFailed`/`deliveryUncertain` line. Quit the app if it is
running, restore the kill switch, keep Fixed Ping untouched/restored, and stop.

### Step 8 — One authorized Crimson lookup (authorized sender device, timed)

From the authorized sender handle in the existing one-to-one iMessage chat, send
one structured request for the captured date. Add a displayed teacher or title
filter if the dashboard has several rows and you want a deterministic single
row. Replace the example date with the captured date; use exact displayed text.

```text
AEGIS ASK CRIMSON 2026-12-16
```

Or, for one captured row with title “Math Help” and teacher “Grace Example”:

```text
AEGIS ASK CRIMSON 2026-12-16 teacher=Grace Example title=Math Help
```

Do not send credentials, personal data or messages outside the approved task.
Wait up to 45 seconds for one reply.

Expected evidence: one reply from the AEGISaegis account; log gains one
`phase25 stage=route result=askSimulated` line; no `deliveryFailed`,
`deliveryUncertain`, `mockFailed` or `askExpired` line.

For an undated `PROVIDER_UNAVAILABLE` snapshot, the expected reply is exactly:

```text
CRIMSON snapshot: provider unavailable
```

Failure conditions: no reply after 45 seconds, more than one reply, a send
failure or a route error. Stop and follow Step 11; do not retry automatically.

### Step 9 — Verify the reply against the captured dashboard (UID 501 and UID 502)

Compare the reply with the exported snapshot:

- it starts with `CRIMSON snapshot` (never `sim CRIMSON`, never a live-fetch
  claim) and is at most 96 UTF-8 bytes;
- page number/total matches the number of matching captured rows;
- title, teacher, room, availability and spot count match the captured row
  exactly; missing room shows `room unknown`, not an invented room;
- date is `YYYY-MM-DD` resolved from the captured date label in
  `America/Chicago`;
- availability wording matches: `OPEN` with count → `N open spots`; `OPEN`
  without count → `open, count unknown`; `FULL` → `full`;
  `UNAVAILABLE` → `unavailable`; `UNKNOWN` → `unknown`;
- no extra fields or rows appear.

For the captured example row, the expected shape is:

```text
CRIMSON snapshot 1/1: Math Help with Grace Example, room F12, 7 open spots, 2026-12-16
```

Check the route log:

```sh
/usr/bin/grep -E '^phase25 stage=(app_listener|route) result=' \
  "$HOME/Library/Logs/AEGIS-crimson-demo.log"
```

Expected evidence: one `READY` line and the expected route result lines only.
Failure conditions: mismatch with the snapshot, simulated wording, missing
snapshot wording, over 96 bytes, or unexpected route events. Stop after this
single lookup and proceed to the refusal checks.

### Step 10 — Refusal checks

Run these in order while the candidate is still running.

**10a. Duplicate request GUID.** A normal iMessage resend creates a new message
GUID, so the same text sent again is a new request, not a duplicate. Do not edit
`chats.db`. Duplicate-GUID refusal is verified offline by candidate self-test
#8. If the same GUID is ever presented, expected evidence is no second reply and
`phase25 stage=route result=duplicate`; failure is a second reply or lookup for
the same GUID.

**10b. Unauthorized sender.** From an iMessage handle that is not the configured
authorized sender, send one structured request for the captured date. The
Messages reader filters to the configured sender, so expect no reply and no new
`askSimulated` line after at least 10 seconds. Failure: any reply or new
successful route result. Do not print or change `sender.conf`.

**10c. Stale snapshot.** Wait until more than 5 minutes after `observedAt`
(use at least 6 minutes). Send one new authorized message for the captured
date. Expected evidence: one reply starting `CRIMSON snapshot` with
`stale data` and no session rows, for example:

```text
CRIMSON snapshot 2026-12-16: stale data (observed 2026-12-16T15:00:00.000Z)
```

Failure: any title, room, availability, spot count or simulated wording, or no
reply. If recaptured fresh during the wait, restart the stale check using the
new `observedAt`. This check does not apply to an undated `PROVIDER_UNAVAILABLE`
snapshot because that state has no `observedAt`; after any wait the reply stays
`CRIMSON snapshot: provider unavailable`. Run 10c only with a dated `DASHBOARD`
snapshot.

**10d. Kill switch.** As UID 502 create the kill-switch file, without
restarting the candidate, then send one new authorized structured request.

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
kill="$HOME/Library/AEGIS Ping Runtime/crimson-snapshot.disabled"
(umask 077; : > "$kill")
[ -f "$kill" ] && echo KILL_SWITCH_ON
```

Expected evidence: exactly one reply `CRIMSON snapshot: disabled`, no lookup
rows, no snapshot read. Natural-language Crimson messages are ignored after the
kill switch, so use the structured `AEGIS ASK CRIMSON <date>` form for this
check. Failure: any rows, availability, live wording or different reply. Stop.

### Step 11 — Shutdown and rollback (UID 502, then UID 501 cleanup)

1. Keep/restore the kill switch, quit the candidate with Command–Q, and verify
   the process is gone and the shared lock is free. Preserve the replay ledger,
   sender configuration, lock file and candidate log for review.

```sh
[ "$(/usr/bin/id -u)" = 502 ] || { echo 'Run as UID 502'; exit 1; }
kill="$HOME/Library/AEGIS Ping Runtime/crimson-snapshot.disabled"
(umask 077; : > "$kill")
/bin/ps -axo pid=,uid=,args= | \
  /usr/bin/grep 'AEGIS Conversation Pilot.app/Contents/MacOS/AEGISMessaging' | \
  /usr/bin/grep -v grep || true
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
```

Expected evidence: no candidate process row; no lock holder rows or warnings.

2. Restore Fixed Ping. Open the existing installed app normally and use its
   existing permission check and manual Start if needed. Do not reinstall or
   modify it. Do not change its Open at Login entry or the Python LaunchAgent.

```sh
/usr/bin/open '/Applications/AEGIS Fixed Ping.app'
```

```sh
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
pid=$(/usr/sbin/lsof -ti -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock")
[ -n "$pid" ] && /bin/ps -p "$pid" -o pid=,uid=,comm=
```

Expected evidence: exactly one Fixed Ping lock holder, owned by UID 502 at
`/Applications/AEGIS Fixed Ping.app/Contents/MacOS/AEGISMessaging`; Fixed Ping
status running. Keep the legacy Python LaunchAgent disabled.

3. Optional data cleanup, only after the candidate is stopped and with approval:
   as UID 501 remove the snapshot file created for the demonstration. Leave the
   directory if future captures are expected; otherwise remove it only if empty
   and its removal is approved.

```sh
[ "$(/usr/bin/id -u)" = 501 ] || { echo 'Run as UID 501'; exit 1; }
/bin/rm -f -- '/Users/Shared/AEGIS Crimson Snapshot/snapshot.json'
/bin/ls -le '/Users/Shared/AEGIS Crimson Snapshot'
```

Expected evidence: snapshot absent; candidate log and replay state preserved.

4. Rollback from a failed candidate: create the kill switch, quit the candidate,
verify no candidate process and no lock owner, then open Fixed Ping normally.
Do not delete the replay ledger or edit `chats.db`; do not retry an uncertain
delivery automatically. If the lock is still held, report it and stop rather
than killing a process.

## Verification and remaining blockers

Verified in this phase:

- Snapshot contract and export behavior inspected against source.
- `snapshot-export.mjs` tests and all Node tests: 31 passed, 0 failed.
- Temporary-directory ACL/mode check: intended `0700`/`0600` plus UID 502
  search/read ACLs accepted by `snapshot-export.mjs` and compiled
  `CrimsonSnapshotReader.document`.
- `/Users/Shared` is sticky mode `1777`; the real exchange directory is absent.
- Staged candidate strict signature, bundle identifier, CDHash, designated
  requirement and five bundled module hashes verified.
- `/Applications/AEGIS Fixed Ping.app` strict signature and CDHash verified;
  `/Users/AEGISaegis/Applications` is mode `0700` owned by UID 502;
  `/Applications` is `root:admin` mode `0775`.
- Node and ancestor ownership/modes verified root-owned and not group/world
  writable.

Not verified, and still requiring approved operator action:

- Creating the real exchange directory and ACLs, or reading the real snapshot
  as UID 502.
- Installing/copying the candidate into UID 502 home, TCC grants (Full Disk
  Access and Automation), UID 502 preflight, and running the candidate as
  UID 502.
- Live Crimson Hub dashboard shape, room extraction, date/availability
  truthfulness, or any live iMessage delivery.
- Whether Fixed Ping currently owns the shared lock; only UID 502 can inspect
  that state reliably.
- A live duplicate-GUID test through normal iMessage; only offline coverage
  exists. Normal resend is a new GUID.
- Durable signing identity, notarization, unattended launchd deployment and
  long-term privacy/audit review. Current ad hoc identity is single-build,
  supervised use only.

No deployment, registration, launch, portal access, Messages access, permission
change or real exchange-directory creation was performed in this phase.
