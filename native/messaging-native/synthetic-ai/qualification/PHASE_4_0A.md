# Phase 4.0A — read-only snapshot provider

Status: offline implementation only. No live Crimson Hub access, no browser
driver, no Messages access, no credentials, no deployment, no enrollment and no
model inference. This document does not claim that the system is live or
production-ready.

## Scope

This phase implements steps 1–3 of the Phase 4.0 plan:

1. A bounded snapshot contract and validator (`native/crimson-hour/snapshot.mjs`)
   that reuses the verified normalization and lookup logic.
2. A Swift provider seam (`CrimsonSnapshot.swift`) and a pinned resource
   boundary (`CrimsonRuntimeResources.swift`).
3. Offline regression tests for the new provider and deployment boundaries.

The architecture stays: Crimson Hub session under UID 501, AEGIS listener under
UID 502, a read-only snapshot file as the only data path, deterministic
interpretation only, Magnitude and the hybrid pipeline disabled.

## Snapshot contract (version 1)

Path (fixed, not request supplied):

```
/Users/Shared/AEGIS Crimson Snapshot/snapshot.json
```

Shape:

```json
{
  "version": 1,
  "state": "DASHBOARD",
  "observedAt": "2026-12-16T15:00:00.000Z",
  "dashboard": {
    "dateLabel": "Wed Dec 16",
    "sessions": [
      { "title": "Math Help", "teacher": "Grace Example", "room": "F12",
        "availability": "OPEN", "spotsRemaining": 7 }
    ]
  }
}
```

- `state` is `DASHBOARD`, `AUTHENTICATION_REQUIRED` or `PROVIDER_UNAVAILABLE`.
  The two non-dashboard states carry no data fields.
- `observedAt` is a strict ISO timestamp. Impossible dates fail closed.
- `dashboard` accepts only `dateLabel`, `sessions` and an optional `empty: true`.
  An empty list is valid only when it is an explicitly confirmed empty date.
- At most 300 sessions. The raw file is limited to 262144 bytes.
- Rows use the same rules as the fixture path: bounded safe text, known
  availability, optional room, and no conflicting availability or spot count.
- Unknown keys are rejected at the top level and in `dashboard`. The Phase 4.0C
  capture utility also rejects unknown keys inside session rows before writing;
  the reader's row normalizer keeps only the reviewed session fields.

Trusted clock: the listener passes its own current `Date()` into the bridge.
A clock inside the snapshot file is unknown-key content and is rejected. A
future-dated observation fails closed. Data older than five minutes returns the
existing `STALE` state with no rows.

Requested date: the requested date never changes the observation time. A date
other than the displayed one returns `DATE_NOT_DISPLAYED`, never zero sessions.

## File boundary

`CrimsonSnapshotReader` refuses:

- a missing file, a symlink (`O_NOFOLLOW`) and a non-regular file;
- an owner other than UID 501;
- a group- or world-writable file;
- a directory that is not owned by UID 501 or is group/world writable;
- an empty file, a file larger than the limit, and invalid JSON;
- a rename over the path during the read (device, inode and modification time
  are compared before and after the read).

A byte check that races a write yields a refusal, not partial data.

## Executable integrity (B6)

The listener runs the bridge as UID 502 while the repository is writable by
UID 501. This phase removes that cross-account code-execution path:

- `CrimsonBridgePins` pins the SHA-256 of `bridge.mjs`, `dashboard.mjs`,
  `fixture.mjs`, `sessions.mjs` and `snapshot.mjs`.
- The listener reads each module with `O_NOFOLLOW`, checks it is a single-link
  regular file, hashes the exact bytes it read, and writes those bytes into a
  fresh `mkdtemp` directory owned by the listener, mode 0700, files mode 0600.
- Node executes the private copy, not the repository path. The hashed bytes and
  the executed bytes are the same bytes, so there is no check-to-execution race
  for the modules. Transitive imports are copied too.
- `/usr/local/bin/node` must be root-owned, group `wheel`, not group/world
  writable, and every ancestor directory must be root-owned and not
  group/world writable. A UID 501 compromise cannot replace the interpreter.
  A root compromise is outside this boundary.
- A bundled app resolves modules from `Contents/Resources/crimson-hour`, so no
  repository path is used at runtime inside an app bundle. A developer console
  binary keeps the repository layout.

## Truthful wording and limits

Snapshot replies start with `CRIMSON snapshot` and never imply a live fetch.
Simulated replies keep `sim CRIMSON`, so existing console suites and their
assertions are unchanged. Every reply is finalized against the existing 96-byte
UTF-8 bound; a reply that would not fit becomes a bounded snapshot message
instead of a misleading one.

## Feature flag and kill switch

- `AEGIS_CRIMSON_SNAPSHOT` must be exactly `1`. Default is off.
- `/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled`
  disables the provider whenever it exists. An unreadable kill-switch path also
  disables it.
- `CrimsonProvider.source()` resolves once to the fixture provider or the
  snapshot provider. `CrimsonResponder(source:)` keeps the existing sender,
  replay, single-flight, deadline and uncertain-delivery checks unchanged.

## Offline verification

```sh
node --test native/crimson-hour/test/*.test.mjs
q=native/messaging-native/synthetic-ai/qualification
sh "$q/crimson-snapshot-tests.sh"
sh "$q/crimson-extended-qualification.sh" --offline --runs 1
sh "$q/local-inference-qualification.sh" --skip-live
sh "$q/pilot-offline.sh" --console-tests
```

The snapshot self-test covers missing, stale, future-dated, malformed,
oversized, wrong-owner, wrong-permission, symlinked and replaced snapshots,
tampered and missing modules, flag and kill-switch behaviour, truthful wording,
unrelated messages, out-of-context cancellation and ordinal requests, and
bundled-app execution from `/`.

## Supervised capture procedure (design only)

Not implemented and not authorized. A capture step must be approved separately.

1. The operator signs in to Crimson Hub in a normal browser under UID 501 during
   a supervised session. No AEGIS process drives the browser in this phase.
2. The operator exports the displayed dashboard to the contract above, or runs a
   separately reviewed capture tool. Writes go to a temporary file in the same
   directory and are renamed into place, never edited in place.
3. Create the directory once, owned by UID 501, mode 0755 so UID 502 can
   traverse it but no other account can write it. The file is owned by UID 501,
   mode 0644.
4. Record the exact capture time in `observedAt`. A capture older than five
   minutes returns `STALE`; capture again instead of extending the window.
5. Ask one approved question within the window. Expect `CRIMSON snapshot ...`
   wording, one row per reply, and `STALE` after the window.

Do not put credentials, cookies or browser profile data in the snapshot.

## Signed deployment stages (not performed)

These require separate written approval:

1. Assemble the candidate listener with `CrimsonSnapshot.swift`,
   `CrimsonRuntimeResources.swift`, `CrimsonLookup.swift` and
   `CrimsonNaturalLanguage.swift`. Copy the five modules into
   `Contents/Resources/crimson-hour` before signing.
2. Sign the app, verify the bundle, and run `--candidate-selftest`.
3. Set `AEGIS_CRIMSON_SNAPSHOT=1` only in the launchd job environment, keep the
   kill-switch file present until the supervised window, and confirm the default
   off state before the window.
4. Grant UID 502 only the permissions the listener needs. The snapshot needs
   read and directory traverse permissions; no Full Disk Access is needed for a
   snapshot read.
5. Run one supervised read-only exchange, then the refusal tests: duplicate
   message, unauthorized sender, stale snapshot, missing snapshot and kill
   switch present.

## Remaining blockers

- The signed candidate listener is not assembled or deployed. The flag,
  kill switch and provider seam exist and are tested, but no installed app uses
  them yet.
- No capture tool exists. Phase 4.0A supports a manual, supervised export only.
- Live portal behavior, room extraction and availability truthfulness remain
  unverified against a real session.
- Live Messages delivery for this path is unverified.
- Phase 4.0B now assembles the candidate with bundled modules and the real
  `PilotCrimson` route; see `PHASE_4_0B.md`. Deployment to UID 502 and live
  verification remain separately unauthorized.
- Magnitude and the hybrid pipeline stay disabled and outside the request path.
