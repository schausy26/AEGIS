# Phase 5.4 — Read-only Crimson provider

## Phase 5.4B review candidate, December 21, 2026

The signed-in dashboard survived one ordinary reload. It showed “Crimson Hour
Sessions not ready or available” without dated listings. This is unavailable,
never confirmed empty, full or signed out. No real listing was captured.
Session lifetime across idle periods, Chrome restarts and SSO expiry is unknown.

The Chrome extension and native messaging adapter are staged only. See
`native/crimson-hour/README.md`. The gated service reads only the separate
bounded status file using the existing checked reader with private modes.
The reader requires the existing snapshot flag and clear UID 502 stop gate.
It downgrades failed captures and missed deadlines independently of the
writer's last good state. Health keeps its existing fields. Management status
can include a validated optional timestamp pair after a success. Older strict
clients reject additional fields, so qualify the paired builds together before
deployment. Default-off responses retain their prior shape. None of these
changes authorize replies or enable a permanent capability.

Offline verification in the isolated checkout:

- All 54 Node tests passed. This includes simulated navigation and native
  messaging, not an installed Chrome extension test. Frontend build and native
  debug compilation passed. The isolated native process ran for four seconds
  with macOS connection errors. Window rendering was not confirmed.
- Swift service type check with an empty test pin passed. Seven new refresh
  checks passed. The wider Swift suite stopped at the socket bind check.
- The Rust timestamp pair test passed. Full Rust suite had 23 passed, 19
  permission failures (17 mock socket binds, route and sysctl), one ignored.

Pending separate approval and verification: extension and pinned native host
installation, signed paired builds and reviewed directory permissions,
unrestricted local socket tests, native UI inspection, a supervised read on
a published date, expiry/stop checks and session persistence. No live provider,
enrollment, service activation, Messages access or deployment changes.

## Phase 5.4A offline qualification, December 21, 2026

Based on 2522a3a. The Node refresher is implemented in this checkout.
Live Crimson remains disabled. Sections 1–7 below preserve the original
design and describe the baseline before 5.4A.

The UID 501 helper requires explicit opt-in and an empty owner-only
0600 regular file named `refresher.enabled` beside the snapshot.
Missing, unreadable, linked or unsafe markers block capture. Any
`refresher.disabled` entry vetoes it. The helper checks before capture,
before atomic replacement and every 100 ms during operation. The UID 502
reply switch remains independent. No operator markers were installed.
A cooperative capture must honor AbortSignal. A timeout bounds the wait,
and an unsettled capture blocks another capture in that instance.

The CLI only accepts `--enable --offline-check` and runs a synthetic
login-page case in a disposable directory. No driver is included.
A failed read publishes a bounded error snapshot and backs off without
advancing the last good observation. The separate status file describes
the last good observation, not current portal connectivity. The two
renames are independent. A status write failure stops the automatic loop.

Verified in this checkout:

- `node --test native/crimson-hour/test/*.test.mjs` passed 50/50.
  Seven new cases cover dashboard and login mapping, malformed input,
  timeout and overlap, stale rejection and backoff, lock and switch
  cancellation, timer and signal-handler cleanup, and clock boundaries.
  The signal test invoked the registered handler in isolation.
- `node native/crimson-hour/live-provider.mjs --enable --offline-check`
  passed. With no arguments the CLI refused and exited 1.
- The export test verified UID 502 and its single read ACL using the
  account name or its exact numeric compatibility UUID in macOS output.
  These checks used temporary files only.

Remaining work includes reviewed read-only browser capture, Swift status
validation, offline listener integration, full milestone checks and a
separately approved supervised run. Only Node checks ran. No live portal,
Messages, deployment, installed ACL, service activation or manifest change.

## Original plan (December 18, 2026)

Base: Phase 5.3 documentation on `feat/crimson-imessage-lookup`. The December 18
supervised run in `PHASE_5_3.md` section 8.9 verified cross-account
authentication, sustained connectivity, graceful shutdown, a cleared recovery
ledger, the offline UI state and automatic reconnection.

## 1. Existing implementation (inspected)

- `native/crimson-hour/provider.mjs` validates one observation and maps
  `UNAUTHENTICATED`, `UNAVAILABLE`, `EMPTY` or `POPULATED` to a snapshot
  document. It rejects unknown and credential-shaped keys. It performs no
  network, browser or credential access. Only the offline mock provider exists.
- `native/crimson-hour/scheduler.mjs` is a pure synchronous stepping scheduler.
  It uses `provider.mjs`, refuses stale observations, applies capped exponential
  backoff, tracks last-known-good status and calls a caller-owned `publish`
  callback. The caller owns the timer. Nothing in `--service` calls it.
- `native/crimson-hour/snapshot-export.mjs` converts operator stdin into one
  validated document and writes it atomically as UID 501 with the UID 502 read
  ACL. The atomic writer is CLI-only and is not exported as a module function.
- `native/messaging-native/synthetic-ai/qualification/CrimsonSnapshot.swift`
  checks file type, owner 501, no group/world write, link count, size, safe
  parent, stable inode and rename during read. `PilotCrimson.swift` is default
  off behind `AEGIS_CRIMSON_SNAPSHOT=1` and rechecks
  `/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled` for
  each reply. UID 501 cannot inspect that UID 502-home kill switch.
- `native/crimson-hour/dashboard.mjs` exports `readDashboard`, a read-only DOM
  reader designed to run inside a browser. The repository has no browser driver
  dependency. `bridge.mjs` reads only a snapshot document, never a browser.
- `ServiceActivationPolicy.approvedForPermanentService` is empty. The permanent
  `--service` agent serves management and capabilities only; it does not poll
  messages or run a refresh scheduler. `ServiceHealthReport` has
  `refreshStatus`, `refreshLastSuccessAt`, `refreshLastObservedAt` and
  `refreshFailureCount`, but production code never fills them.

## 2. Minimum changes

Keep the checked snapshot file as the only cross-account data path. Run the live
reader and scheduler under UID 501. Keep UID 502 as a snapshot consumer. Add no
browser, network or credential access to the service account, listener or
bridge.

1. **Live observation adapter (UID 501)**
   - Add a small adapter that accepts the existing `readDashboard` output from
     an injected, approved browser capture callback.
   - Map results only to the existing provider observation shape. Treat a
     login page as `UNAUTHENTICATED`, a missing or invalid page as `UNAVAILABLE`,
     a confirmed empty date as `EMPTY`, and rows as `POPULATED`. Refuse
     conflicting availability and unknown fields through
     `observationToDocument`.
   - Do not read or export cookies, storage, headers, passwords, MFA data, URLs
     or profile paths. Do not submit forms or click sign-up.
   - Browser capture must be async. The current scheduler and
     `readProviderObservation` are synchronous, so add a bounded async path
     with timeout and cancellation, while keeping the existing synchronous API
     and tests unchanged.

2. **Operator-run live refresher (UID 501)**
   - Add a small refresher process using `createRefreshScheduler` with the live
     adapter. The refresher owns the timer and stops on SIGTERM/SIGINT.
   - Refuse any account other than UID 501, any missing explicit opt-in flag
     and any missing or unreadable UID 501-owned kill switch. Check the switch
     before each capture and before publication. Add a single-instance lock.
   - Publish only validated documents through one atomic writer shared with
     `snapshot-export.mjs`. On authentication loss or capture failure, publish
     the validated `AUTHENTICATION_REQUIRED` or `PROVIDER_UNAVAILABLE` state
     with backoff. Never publish stale observations as current.
   - Log only fixed event labels and counts. Never log page text, student data,
     cookies, paths or raw errors.

3. **Refresh status without inventing state**
   - Have the refresher atomically write a bounded UID 501-owned status file
     beside the snapshot with the scheduler fields only. Give UID 502 read-only
     access through the same least-privilege ACL pattern.
   - Add a strict Swift reader for that file and copy the values into
     `ServiceRefreshStatus` when health is written. Keep the existing health
     fields and schema. Refuse unknown keys, wrong owner or mode, unsafe parent,
     extra links and oversized input.
   - If status propagation is deferred, leave the refresh fields at `none` and
     label them unavailable. Do not invent a failure count.

4. **Snapshot consumer and capability text**
   - Keep the existing snapshot path, lifecycle, freshness checks, reply limit
     and `PilotCrimson` gates. Do not add a new direct provider path.
   - Update the capability label or summary only where it says "snapshot" and
     would mislead once a live refresher feeds the file. Keep reply wording
     truthful and bounded to 96 bytes. Stale data must stay explicit.
   - Keep `ServiceActivationPolicy.approvedForPermanentService` empty in this
     phase. Activation in the permanent service is a separate reviewed change
     after qualification. Supervised checks may use the candidate listener with
     the existing flag and kill switch.

5. **Docs and pins**
   - Update `README.md`, `ARCHITECTURE.md`, `native/crimson-hour/README.md` and
     this plan when implementation lands. Keep the default-off and inactive
     statements until activation is approved.
   - If any bundled module changes, update the pins in
     `CrimsonRuntimeResources.swift` and the copy list in `stage.sh`. Keep the
     reviewed modules under the existing bundle-integrity check.

## 3. Dependencies

- Separate approval for a read-only browser capture path under UID 501. Check
  existing tools and caches first. Ask before installing any browser driver or
  package. The repository has no such dependency now. Offline implementation
  and tests use an injected fake capture.
- A supervised, manually signed-in operator browser session for the later live
  check. No enrollment, write, submission, Messages access or model fallback.
- A UID 501-owned kill switch path outside the UID 502 home, because UID 501
  cannot read the existing UID 502 kill switch. The existing UID 502 kill switch
  stays authoritative for replies.
- The existing proposed snapshot directory and ACL
  (`/Users/Shared/AEGIS Crimson Snapshot`). Confirm the actual owner and modes
  during supervised setup. Align the conflicting mode notes in
  `CrimsonSnapshot.swift` and `README.md` without weakening the checks.
- No live service start, installed-app change, manifest change, LaunchAgent
  load or real ACL change during implementation.

## 4. Affected files

| File | Change |
| --- | --- |
| `native/crimson-hour/live-adapter.mjs` (new) | Maps read-only page capture to validated provider observations. |
| `native/crimson-hour/live-provider.mjs` (new) | UID 501 refresher with flags, kill switch, lock, timer and atomic publication. |
| `native/crimson-hour/snapshot-publish.mjs` (new) or `snapshot-export.mjs` | Shared atomic snapshot writer with the existing ACL. |
| `native/crimson-hour/provider.mjs` | Add bounded async observation read if needed; keep sync path unchanged. |
| `native/crimson-hour/scheduler.mjs` | Add bounded async tick path; keep existing sync behavior. |
| `native/crimson-hour/test/*.test.mjs` | Offline adapter, async scheduler, writer and status tests. |
| `native/messaging-native/synthetic-ai/qualification/CrimsonSnapshot.swift` | Strict status-file reader if adopted; mode-note cleanup. |
| `native/messaging-native/synthetic-ai/qualification/ServiceAgent.swift`, `ServiceLifecycle.swift` | Populate and validate refresh status only; no provider or browser in the service. |
| `native/messaging-native/synthetic-ai/qualification/ServiceCore.swift`, `PilotCrimson.swift` | Truthful capability text; gates stay default off. |
| `native/messaging-native/synthetic-ai/qualification/CrimsonRuntimeResources.swift`, `stage.sh` | Pin and bundle updates only if bundled modules change. |
| `README.md`, `ARCHITECTURE.md`, `native/crimson-hour/README.md`, `PHASE_5_3.md`, `PHASE_5_4.md` | Truthful status and supervised procedure. |

## 5. Security requirements

- Account isolation stays intact. UID 501 runs capture, browser and scheduler.
  UID 502 never reads browser state, cookies, credentials, headers or URLs.
- The only cross-account inputs are the checked snapshot file and the optional
  checked status file. Both are UID 501 owned, non-writable by group/world,
  single-link regular files under a safe non-writable directory, opened with
  no-follow and bounded size. The snapshot reader keeps its rename and
  modification-time checks.
- Default deny. The live refresher needs the explicit opt-in flag and the UID
  501 kill switch; the listener needs `AEGIS_CRIMSON_SNAPSHOT=1` and the UID 502
  kill switch. A missing or unreadable flag or switch fails closed.
- Read-only only. Capture reads the rendered dashboard. It never enrolls,
  clicks sign-up, submits forms, writes portal state or retries a write. The
  existing parser still refuses write-shaped requests. No model fallback.
- Observation input is untrusted. Reject unknown keys, credential-shaped
  fields, extra session fields, unconfirmed empty dates, future or stale
  timestamps, oversized input and conflicting availability. Validate with the
  existing reviewed modules before atomic publication.
- Bound time, size and rate. Use one capture at a time, a hard capture timeout,
  the existing refresh interval, capped failure backoff and bounded log fields.
  Cancel in-flight capture on shutdown or kill switch.
- Preserve exact CDHash peer authentication, the signed external client-pin
  manifest, deny-all defaults, read-only management protocol and kill switches.
  Change no ACL, LaunchAgent, installed app or trust setting in implementation
  work.

## 6. Acceptance criteria

1. Offline adapter tests cover populated, confirmed empty, unauthenticated,
   unavailable, invalid page, login page, empty-with-rows and conflicting
   availability, and prove credential-shaped and unknown fields are refused.
2. Async scheduler tests cover timeout, cancellation, stale refusal, failure
   backoff cap, publication failure, kill-switch disable during a run and clean
   signal stop. Existing sync tests still pass unchanged.
3. Atomic snapshot and status writes keep owner 501, bounded size and least
   privilege; the Swift readers accept valid files and refuse wrong owner,
   wrong mode, symlink, hard link, unsafe parent, rename during read and extra
   keys.
4. A local offline end-to-end test feeds a fake capture through the refresher,
   snapshot reader and `PilotCrimson`, and checks `CRIMSON` reply wording,
   freshness, stale state and the 96-byte limit with no live portal.
5. A later supervised, separately approved live check uses one operator browser
   session and one allowed date range. It performs one read-only capture,
   publishes one snapshot, shows a current reply through the UID 502 candidate
   with the flag on and kill switch absent, then disables the helper and proves
   the reply stops. It also proves stale data is never shown as current and no
   write, enrollment, credential log or UID 502 browser access occurs.
6. Required implementation checks pass when code lands: `npm run build`,
   `cargo test --locked --manifest-path src-tauri/Cargo.toml`,
   `node --test native/crimson-hour/test/*.test.mjs`,
   `crimson-snapshot-tests.sh`, `pilot-offline.sh --console-tests`,
   `crimson-extended-qualification.sh --offline --runs 1`, and a native launch
   for UI or IPC changes. These suites were not run for this documentation-only
   work.
7. Permanent service capability approval stays empty, Crimson stays disabled,
   and the installed deployment stays unchanged until a separate supervised
   activation step.

## 7. Out of scope

- Enrollment, writes, sign-up clicks, form submissions and Messages access.
- Live portal access during implementation or offline qualification.
- Installing a browser driver without checking caches and asking first.
- Enabling Crimson in the permanent service, editing the LaunchAgent or
  changing the installed apps or manifest.
- Any live model fallback or paid API.
