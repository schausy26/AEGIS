# Phase 4.0B — deployable Crimson listener qualification

Status: offline implementation and mock qualification only. Phase 4.0C adds the
deployment preflight, capture contract and supervised runbook in
`PHASE_4_0C.md`. The candidate listener is assembled and signed ad hoc in an
isolated staging directory. It is
not deployed to UID 502, not launched against Messages, and not live or
production-ready. No live Crimson Hub access, Messages delivery, enrollment,
credential or cookie access, inference, sudo, permission change on real
directories, or deployment was performed.

## What changed

- `stage.sh --conversation-candidate` now compiles the Crimson Swift sources
  (`CrimsonLookup`, `CrimsonNaturalLanguage`, `CrimsonSnapshot`,
  `CrimsonRuntimeResources`, `PilotCrimson`, `CrimsonCandidateTests`) into the
  candidate executable with `-framework CryptoKit`.
- All five pinned modules (`bridge.mjs`, `dashboard.mjs`, `fixture.mjs`,
  `sessions.mjs`, `snapshot.mjs`) are copied to
  `AEGIS Conversation Pilot.app/Contents/Resources/crimson-hour` before signing.
  The signed app resolves resources from its own bundle; no repository path is
  used at runtime.
- `PilotApp.start` uses `PilotCrimson` as the real route responder. The previous
  inference call was removed from the candidate listener. Natural-language
  admission is `CrimsonNaturalLanguage.mayBeCrimson` gated on the snapshot
  feature and the kill switch.
- `PilotCrimson` fails closed when the feature flag is absent, when the kill
  switch exists or cannot be read, and for non-Crimson ASK messages. The kill
  switch is rechecked for every message, so creating the switch file blocks
  further lookups without a restart. No model, hybrid pipeline or enrollment
  path exists in this responder.
- Enrollment previews now choose their prefix for the selected reply mode, so
  `CRIMSON snapshot preview (not enrolled): ...` stays inside the 96-byte bound
  instead of overflowing after relabelling.
- `snapshot-export.mjs` is a small operator utility that converts a manually
  supplied dashboard JSON object into the versioned snapshot, validates it with
  `snapshot.mjs`, and replaces the snapshot atomically.

The existing sender authorization, size limits, replay ledger, single-flight
worker, deadline and uncertain-delivery handling in `SyntheticMessagingRoute`
and `MessagePolicy` stay unchanged.

## Cross-account exchange boundary

The previously proposed directory under `/Users/AEGISaegis/Library` cannot work
without weakening account isolation: on this Mac `/Users/AEGISaegis/Library` is
`drwx------` owned by UID 502 (`AEGISaegis`). UID 501 cannot create or maintain
an entry there, and granting UID 501 write access to UID 502's Library would be
a larger permission change than this feature needs. No real directory was
created or changed during this session.

Proposed exchange location:

```
/Users/Shared/AEGIS Crimson Snapshot/snapshot.json
```

- `/Users/Shared` is `root:wheel` mode `1777` (sticky). The sticky bit stops
  other local accounts from renaming or deleting the UID 501 directory.
- Directory `/Users/Shared/AEGIS Crimson Snapshot`: owner UID 501
  (`exampleuser`), mode `0700`, one ACL entry
  `user:AEGISaegis allow search`. Only UID 501 writes. UID 502 can traverse to
  the fixed file name; other local accounts get no access and cannot list the
  directory.
- File `snapshot.json`: owner UID 501, mode `0600`, one ACL entry
  `user:AEGISaegis allow read`. `snapshot-export.mjs` sets this ACL on each
  temporary file before the atomic rename, so replacement keeps the reader
  grant. The listener rejects a wrong owner, group/world-writable file or
  directory, symlink, multiple hard links, empty or oversized file, malformed
  JSON, and a rename during a read.
- No executable content, credentials, cookies or browser profile data belongs
  in this directory. Content is untrusted data validated by `snapshot.mjs`.
- Freshness uses the listener's own `Date()` clock; a clock in the file is an
  unknown key and is rejected. Capture older than five minutes returns `STALE`.
- UID 501 is the trusted writer account. A compromise of UID 501 can forge
  fresh snapshot data; that is the accepted trust boundary for this read-only
  design. A root compromise is out of scope.

One-time operator setup (not run in this session):

```sh
mkdir -m 700 "/Users/Shared/AEGIS Crimson Snapshot"
chmod +a "user:AEGISaegis allow search" "/Users/Shared/AEGIS Crimson Snapshot"
ls -lde "/Users/Shared/AEGIS Crimson Snapshot"
```

## Candidate assembly and signing status

Build and candidate self-test command (already run):

```sh
sh native/messaging-native/synthetic-ai/qualification/stage.sh --conversation-candidate
```

Latest staged result:

```
QUALIFICATION_STAGE=/Users/Shared/AEGIS-phase25.H2WzRPBB
SERVER_CDHASH=9d05247657454865f463ceac47ef4754fdd553f6
CLIENT_CDHASH=65dace1c3cb29b6a363cc0ab5a5e2723d70e4bd3
GUARDIAN_CDHASH=9a27fc8903bbff2c8bb2cef31366030dcc0916c4
```

- The app compiled, bundled all five pinned modules with matching SHA-256
  hashes, signed with the existing ad hoc scheme
  (`Identifier=com.aegis.phase25.pilot.H2WzRPBB`, `Signature=adhoc`) and passed
  `codesign --verify --deep --strict`.
- No Developer ID, notarization or provisioning identity was used or created.
  The candidate is signing-ready but not notarized; a separate signing step
  with an already authorized identity remains an operator decision.
- Existing reciprocal CDHash checks and signing flow were preserved. The
  candidate no longer contacts the inference server; that server is still
  compiled and pinned by the existing stage flow but is unused by the listener.
- Stage directories are temporary files outside the repository; they are not
  installed, not registered at login and not deployed to UID 502.

## Test results

Candidate-level self-test, run inside the signed app bundle from `/` with mock
replies and temporary synthetic snapshots (25 checks passed, plus the existing
reply-compile check):

- 1 feature disabled (natural language ignored, structured refused)
- 2 feature enabled with valid synthetic snapshot (natural and structured)
- 3 missing snapshot
- 4 stale snapshot
- 5 future-dated snapshot
- 6 malformed snapshot
- 7 unauthorized sender
- 8 duplicate request
- 9 unrelated message
- 10 kill switch active, plus a switch created after startup
- 11 tampered bundled resource
- 12 missing bundled resource
- 13 execution outside the repository with bundle resources
- 14 expired deadline failure
- 15 non-Crimson ASK not sent to inference (fixed refusal)
- 16 enrollment wording never enrolls

Existing offline suites rerun:

- Node tests: 29 passed, 0 failed (includes 4 `snapshot-export` tests).
- `crimson-snapshot-tests.sh`: 50 checks, `phase40a stage=self_test result=PASS`.
- `crimson-extended-qualification.sh --offline --runs 1`: 243 cases, reply,
  intent, date and teacher all 1.0; fallback 9/9; scenarios 33–34 PASS.
- `local-inference-qualification.sh --skip-live`: 97 adapter checks passed, 0
  failed; harness PASS; live inference disabled.
- `pilot-offline.sh --console-tests`: exit 0, `PARTIAL (fresh offline
  evidence)`; console 18/18 and route suites 10/10 passed.

Limitation: the candidate self-test ran as UID 501 in staging. Running the app
as UID 502 and a real Messages exchange were not tested. A console test or a
UID 501 self-test is not proof that the deployed listener works.

## Supervised capture workflow

The capture utility is inspectable and local. It does not read a browser,
portal, cookies or credentials. The operator must still supply truthful data
from the displayed dashboard during an approved supervised session.

1. Obtain separate approval for the capture window, allowed date range and
   snapshot location. Keep the kill-switch file present until the window.
2. Create the exchange directory once with the operator setup above. Confirm
   the directory owner is UID 501, mode `0700`, with the single UID 502 search
   ACL. Do not create it inside UID 502's Library.
3. In a normal browser under UID 501, manually sign in to Crimson Hub and read
   the displayed dashboard. Do not let AEGIS or a script drive the browser.
4. Prepare one JSON object matching the contract, for example:

   ```json
   {"dashboard":{"dateLabel":"Wed Dec 16","sessions":[{"title":"Math Help","teacher":"Grace Example","room":"F12","availability":"OPEN","spotsRemaining":7}]}}
   ```

   Use the displayed date label and rows only. Omit `observedAt` to stamp the
   host's current time, or supply the exact capture time. An empty list needs
   `"empty":true` to confirm the date is empty. No cookies, tokens, paths or
   notes go into the file.
5. Validate without writing, then write atomically:

   ```sh
   node native/crimson-hour/snapshot-export.mjs --stdout < capture.json
   node native/crimson-hour/snapshot-export.mjs < capture.json
   ```

   Expect `CAPTURED observedAt=...`. Check `ls -le` shows owner 501, mode
   `0600`, one `user:AEGISaegis allow read` ACL entry.
6. During the window, with separate deployment approval, launch the candidate
   listener as UID 502 with `AEGIS_CRIMSON_SNAPSHOT=1` only for that process
   and the kill-switch file absent. Send one approved message from the
   authorized sender. Expect one `CRIMSON snapshot ...` reply within 96 bytes.
   A capture older than five minutes must return stale data with no rows.
7. Run refusal checks: resend the same message GUID (duplicate refused), send
   from an unauthorized sender (ignored), ask after five minutes (stale),
   move the snapshot away (provider unavailable), then create
   `/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled`
   (further replies say disabled without a restart). Stop the listener and
   restore the kill switch after the window.

## Phase 4.1A natural-language SQL admission repair

A supervised live demonstration received the structured reply but recorded
`malformed` for `Does Caron have Crimson tomorrow?`. The candidate reader
transform in `stage.sh` returned `m.text` only for `AEGIS PING` or the
`AEGIS ASK ` prefix. Natural-language messages therefore reached
`SyntheticMessagingRoute.receive` with a null body and hit the malformed guard
before the natural-language gate ran.

The candidate transform now returns bounded text (`1...1024` UTF-8 bytes) for
any text message from the authorized one-to-one sender. The route still
applies sender authorization, replay protection, message limits, the
default-off feature flag, the kill switch, and the deterministic
natural-language gate. Production Fixed Ping keeps its exact `AEGIS PING`
reader. `CrimsonNaturalLanguage` also accepts `nvm` as cancellation wording.

`CrimsonCandidateTests` now polls a temporary synthetic SQLite database through
the candidate `CheckedMessageSource` and feeds the decoded rows into the real
`SyntheticMessagingRoute` and `PilotCrimson`. The signed candidate self-test
covers natural-language requests, follow-ups, `actually nvm`, unrelated
messages, unauthorized senders, malformed structured commands, oversized
messages, replay, disabled feature, and active kill switch.

New staged candidate:

```
QUALIFICATION_STAGE=/Users/Shared/AEGIS-phase25.MLaCAEBi
Identifier=com.aegis.phase25.pilot.MLaCAEBi
CDHash=6b865de968703faa101a2fcda1c57beb79135300
```

## Remaining deployment blockers and operator steps

- Separate written approval is needed to create the real exchange directory,
  install the candidate for UID 502, stop Fixed Ping if the shared listener
  lock requires it, and run any live Messages exchange.
- The listener still uses the existing Fixed Ping locks, sender allowlist,
  protected state and AppleScript reply helper. Deployment must preserve those
  identities and the installed Fixed Ping bundle.
- A stable UID 502-accessible app location, proper signing identity if
  required for deployment, and a reviewed launchd job are not installed.
- Live portal content (rooms, availability, dates) has not been verified.
- Live Messages delivery for this candidate has not been verified.
- The bundled capture procedure is manual; no browser automation exists.
