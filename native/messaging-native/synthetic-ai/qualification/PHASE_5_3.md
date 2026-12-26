# Phase 5.3 — read-only Command Center management integration

Status: implemented and tested offline. No LaunchAgent was installed, loaded,
or activated. No installed application was replaced. No live Messages or
Crimson Hub access, enrollment, message delivery, inference activation,
credential use, paid call, model download, TCC change, trust change, Gatekeeper
change, or real ACL change was performed by this work. The Crimson kill switch
remains active.

Base checkpoint: `43877b1` on `feat/crimson-imessage-lookup`.

The deployment-readiness review of December 17, 2026 is in section 4.1. It
breaks the pin cycle with a signed external client-pin manifest. It verifies
manifest rotation, tampering rejection, rollback, and independent signing
offline. It inspects every synthetic UI state. It installs nothing and starts
no live service.

## 1. Operator-provided supervised deployment evidence

The following results were reported by the operator on December 17, 2026 for
the installed Phase 5.2 candidate. They are recorded here as operator-provided
evidence, not as tests newly executed during Phase 5.3.

- Permanent signed service installed under UID 502.
- Installed CDHash: `aea1ca114e5f14755b098d394a7a6da4d0375718`.
- Stable signing and permission persistence passed.
- LaunchAgent bootstrap did not automatically start the service.
- Controlled startup succeeded with PID 98876.
- Management socket owner UID 502, mode `0600`.
- Exclusive listener lock acquired.
- SIGTERM produced exit code 0, removed the socket, released the lock, and
  reset the recovery ledger.
- Subsequent manual startup produced PID 99215.
- One supervised SIGKILL caused automatic recovery to PID 99288, with
  `launchAttempt=2` and `backoff_ms=1000`.
- Recovered service reported ready and held the exclusive listener lock.
- Final SIGTERM produced exit code 0, `runs=3`, state not running, and an empty
  recovery ledger.

This evidence verifies the manual-start boundary, live startup, graceful stop,
and one crash recovery. It does not verify Phase 5.3 management client access.
The Phase 5.3 candidate was not installed, and the real service was not started.

## 2. Lifecycle defect fixed

During graceful shutdown, the previous health write reported `state=stopped`
but `listenerLock=held` even though cleanup had released the real lock.

Cause: `ServiceAgent.writeHealth` derived `listenerLock` from service state
(`state == .refused ? "none" : "held"`) instead of actual lock ownership. The
shutdown path also wrote stopped health before releasing the final lock
reference.

Changes in `ServiceAgent.swift`, `ServiceLifecycle.swift`, and
`ServiceLifecycleTests.swift`:

- Health now receives an explicit lock token from actual ownership through
  `ServiceListenerLock.token(held:)` (`held` or `none`).
- Shutdown cancels the heartbeat timer, drains its queue, closes the listener,
  unlinks only the bound socket identity, resets the recovery ledger, releases
  the exclusive listener lock, finishes the lifecycle transition, and then
  writes stopped health with `listenerLock=none`.
- A failed startup after lock acquisition releases the lock before writing
  refused health. Crash-loop stop and early refusal paths write `none`.
- Socket removal uses `ServiceSocketCleanup.unlinkIfOwned`, which checks owner,
  socket type, device, and inode. A replaced path is not removed.
- Regression coverage adds:
  - successful shutdown: stopped health reports `none` in memory and JSON;
  - failed startup: refused health reports `none` and a fixed reason;
  - crash-loop stop: reports `none`;
  - interrupted recovery: persisted launch state resumes at attempt 2 with
    1000 ms backoff; a clean stop saves an empty ledger;
  - stale health: existing 30-second staleness check;
  - resource cleanup: bound socket removal, refusal for a different inode,
    untouched replaced path, and no socket left after shutdown;
  - management boundary directory validation, owner-only creation, refusal of a
    group-readable directory, and exact temporary ACL entries.

## 3. Phase 5.3 read-only management architecture

### Swift service boundary

- Health and recovery files stay private in
  `/Users/AEGISaegis/Library/AEGIS Conversation Service/` (UID 502, directory
  `0700`, files `0600`). UID 501 is not granted access to this directory.
- The management socket moves to the dedicated boundary
  `/private/tmp/com.aegis.conversation.502/management.sock`.
- `ServiceManagementBoundary` creates or validates the socket directory as
  owner UID 502 mode `0700`. Existing wrong-owner, wrong-type, symlink, or
  wrong-mode paths are refused, not repaired.
- After bind, the service applies one exact extended ACL entry to that
  directory and socket through `ServiceManagementAcl.c`:
  - directory `/private/tmp/com.aegis.conversation.502`:
    `user:exampleuser allow search`
  - socket `management.sock`: `user:exampleuser allow write`
- Modes remain directory `0700`, socket `0600`, owner UID 502. There is no
  listing, read, write, or search grant on `/Users/AEGISaegis`, no change to
  `~/Library`, and no network port.
- Server authorization still requires peer UID 501 and an exact lowercase
  40-hex CDHash pin from the same-socket audit token. The pin list is not
  compiled into the service. The service reads a signed external manifest at
  `/Users/AEGISaegis/Library/AEGIS Conversation Service/approved-clients.json`
  for each connection. It is authenticated by an Ed25519 key compiled into the
  service through `AEGIS_CLIENT_PIN_PUBLIC_KEY`. If the manifest is absent,
  malformed, wrong owner, wrong mode, has more than one link, has a bad
  signature, or names invalid pins, the service falls back to an empty
  deny-all list with reason `pin_configuration_invalid`.
- Manifest schema: version `1`, `allowedClientUID` `501`, `generation` integer
  `1..1000000000`, `approvedClientPins` one to eight unique sorted lowercase
  40-hex hashes, and a base64 Ed25519 `signature`. Signed payload:
  `aegis-client-pin-manifest-v1\nallowedClientUID=501\ngeneration=N\napprovedClientPins=p1,p2\n`.
- The service reloads the manifest for each connection and keeps the highest
  accepted generation in memory. A lower generation is refused while the
  service runs with reason `pin_generation_rollback`. After a supervised
  restart the service accepts a lower generation for rollback.
- The offline helper `client-pin-manifest.sh` and `ClientPinManifestTool.swift`
  generate the keypair, sign a manifest, and verify a manifest. It changes no
  keychain, trust, ACL, LaunchAgent, or installed app.
- This removes the reciprocal pin cycle. The Command Center still pins the
  service CDHash at build time from `AEGIS_SERVICE_CDHASH_PIN`. The service no
  longer pins the Command Center at build time. To rotate the Command Center,
  sign a new manifest generation with the operator key and install it. The
  Command Center does not need a rebuild unless its own CDHash changes.
- `ServiceManagementAcl.c` uses `lstat` before it changes any entry and applies
  the ACL through `acl_set_link_np`, so a symlink cannot redirect the change.
  It requires the socket to be a regular owner-only socket in mode `0600`
  before it adds the single write ACL entry.
- `ServiceManagementBoundary.prepareSocketPath` removes a stale socket only
  when the object is owned by UID 502 and is a socket. It refuses every other
  object and never deletes a replaced path.
- The ACL code runs only when the service itself binds the management socket
  under supervised operator startup. No real ACL was changed in this work;
  tests applied the helper only to temporary paths.

### Rust Command Center backend

Implemented in `src-tauri/src/conversation_service.rs` and registered as the
Tauri command `conversation_service_status`:

- One read-only command returns a typed camelCase status object.
- It makes two separate authenticated connections per poll: `status` and
  `capabilities`. It never sends a control or mutation command.
- Before connect it validates local UID 501, socket owner UID 502, socket type,
  mode `0600`, absence of group/world write bits, parent directory owner UID
  502 and mode `0700`.
- After connect it checks kernel peer UID 502 and verifies the peer audit token
  against an exact CDHash requirement through the macOS Security framework.
  The service CDHash pin is read at build time from
  `AEGIS_SERVICE_CDHASH_PIN`. If the pin is absent or invalid, the client fails
  closed with `unauthorized`. No writable pin file exists.
- Request and response bounds match the service protocol: request under 256
  bytes, response bounded at 2048 bytes, 1500 ms socket timeout per request.
- Responses use protocol version 1 with strict deserialization. Unknown fields,
  wrong commands, wrong identity labels, malformed fields, invalid result
  values, and bad timestamps are rejected. A different version returns
  `incompatible_protocol` with the observed version.
- Explicit states: `connected`, `stale`, `offline`, `unavailable`,
  `unauthorized`, `incompatible_protocol`, `timeout`, `disconnected`, and
  `malformed_response`.
- Freshness: `updatedAt` is parsed as UTC. Older than 30 seconds or more than
  5 seconds in the future is `stale`, never current. `operational` is true only
  for a current heartbeat, `state=ready`, `listenerLock=held`, and at least one
  implemented capability. A connected service with no capability is not shown
  as operational.
- Disconnected, unauthorized, incompatible, timeout, malformed, and offline
  results clear snapshot fields and capabilities. The frontend never keeps old
  data as current.
- Recovery is visible through `launchAttempt`, `state`, and `serviceReason`.
  Refresh is visible through refresh status, failure count, and timestamps
  returned by the service.

### Command Center UI

Implemented in `src/modules/service/ConversationService.tsx`,
`src/modules/service/service.css`, and `src/App.tsx`:

- New `Conversation Service` module in the existing navigation, visual style,
  and command palette, with Option-8 navigation.
- Polls the read-only command every 5 seconds and shows connection state,
  operational status, service state, listener lock, last heartbeat and age,
  protocol version, identity, launch attempt, recovery status, refresh status,
  and capability list with state, implementation, read-only flag, and
  authorization.
- Shows explicit banners for stale health, unauthorized, incompatible protocol,
  timeout, disconnect, malformed response, and offline service.
- Clears live panels when disconnected and shows a clear "NO LIVE DATA" state.
- Has no activation buttons or fake controls. The only control statement is a
  locked read-only notice. No mock success state is presented as real.

## 4. Tests and qualification results

All commands were run under UID 501 on December 17, 2026. Only synthetic or
mocked data was used. The real service was not started.

| Command | Result |
| --- | --- |
| `sh native/messaging-native/synthetic-ai/qualification/crimson-snapshot-tests.sh` | Exit 0; 256 PASS lines including lifecycle cleanup, interrupted recovery, stale health, socket identity cleanup, bounded directory checks, exact ACL checks, signed manifest rotation, rollback, tampering, and socket safety; `phase40a stage=self_test result=PASS`. |
| `cargo test --locked --manifest-path src-tauri/Cargo.toml conversation_service -- --nocapture` | 21 passed, 0 failed. Covers malformed responses, stale health, timeout, unavailable socket, unsafe permissions, wrong owner, unauthorized denial, wrong/unconfigured peer CDHash pin, incompatible protocol, unexpected disconnect, failed recovery, reconnection, both status/capabilities requests, peer-pin policy cases, and stored-state handling. |
| `cargo test --locked --manifest-path src-tauri/Cargo.toml -- --nocapture` | 40 passed, 0 failed; doc tests 0. |
| `cargo fmt --manifest-path src-tauri/Cargo.toml -- --check` | Exit 0. |
| `npm run build` | Exit 0; TypeScript and Vite production build completed. |
| `node --test native/crimson-hour/test/*.test.mjs` | 43 passed, 0 failed. |
| `sh .../crimson-extended-qualification.sh --offline --runs 1` | Exit 0; 243 cases; reply/intent/date/teacher 1.0; fallback 9/9. Existing 243-case corpus preserved. |
| `sh .../pilot-offline.sh --console-tests` | Exit 0; final `PARTIAL` expected for partial offline mode. |
| `sh .../stage.sh --conversation-candidate` | Exit 0; 318 PASS lines; `phase40b stage=candidate_selftest result=PASS`; candidate stage `/Users/Shared/AEGIS-phase25.PRlJ45CS`; ad hoc signing unchanged. |
| `sh .../service-launch-agent.sh` | Exit 0 from earlier Phase 5.2 check; plist generator unchanged; no LaunchAgent installed. |

The Swift and Rust tests use temporary paths and mocked sockets under UID 501.
They do not prove real UID 501 to UID 502 operation. The real management socket
boundary, ACL application, service pin approval, and Command Center connection
need the supervised steps below.

## 4.1 Deployment-readiness review (December 17, 2026)

This review was done offline under UID 501. It used only temporary files and
synthetic data. It did not install, load, start, or replace any real service,
ACL, LaunchAgent, or app. Review artifacts are in
`.build/phase53-review-artifacts/` (ignored by git). The review keypair is an
ephemeral qualification key, not production custody. To keep the key out of the
repository, generate a new production keypair at deployment time.

### Manifest verification (temporary directory, now deleted)

A fresh independent keypair was generated. Public key:
`5joLtu9YtI/m6WUskFx3QHnULqUjRgOtSkLfJrY3Txs=`. Private key mode: `0600`.

| Check | Result |
| --- | --- |
| Generation 1 with pin A | Valid in the installer check and the service loader. |
| Rotation to generation 2 with pin B | Valid. |
| Rollback to generation 1 | Valid after restart; refused while running with `pin_generation_rollback` in Swift tests. |
| Tampered generation field | Exit 1, `ERROR: manifest signature is invalid`. |
| Manifest checked with the compiled review key | Exit 1, signature invalid. |
| Wrong key, malformed fields, wrong UID, invalid pin, wrong mode | Refused with deny-all `pin_configuration_invalid`. |

### Qualification artifacts (built, not installed)

| Item | Value |
| --- | --- |
| Service app | `/Users/Shared/AEGIS-phase25.I0zyelbq/AEGIS Conversation Pilot.app` |
| Service identifier and CDHash | `com.aegis.conversation.service`, `643b6e1b41f348488598b38ea455ca42361e40d2` |
| Service designated requirement | `identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"` |
| Command Center app | `.build/phase53-review-artifacts/AEGIS Command Center.app` |
| Command Center identifier and CDHash | `com.aegis.commandcenter`, `6b424230b51d1211c50ac86fe68f332003653c33` |
| Command Center designated requirement | `identifier "com.aegis.commandcenter" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"` |
| Signing identity | `AEGIS Development`, fingerprint `354594A91293C355EEBAE71032F06735805C34D4` |
| Manifest | `.build/phase53-review-artifacts/approved-clients.json`, generation 1, pin `6b424230b51d1211c50ac86fe68f332003653c33`, signature valid |
| Manifest SHA-256 | `d34d879220c4355c995c31131203d3d2ddcc5a5fc85ded330232247e1dfe6e10` |
| Compiled client pin public key | `bc96yqZy1cMX0HwKeAzq1kIv/oKXHNIZ6z7MhdqgNMU=` |
| Public key file SHA-256 | `bcb9f2757c20829063821a7abac25815b04e417cdc7c141de45c6f0730bac5bd` |
| Receipt | `.build/phase53-review-artifacts/receipt.txt` |

### Suite results

See the table in section 4. The final review run returned exit 0 for all
suites: snapshot tests, full Cargo tests (40 passed), Node tests (43 passed),
extended offline qualification (243 cases), pilot offline console tests (final
`PARTIAL` expected offline), LaunchAgent lint (not installed), `cargo fmt
--check`, and `npm run build`. Summary:
`.build/phase53-review-suites-summary.txt`.

### Synthetic UI review

Every state was checked with synthetic data through a temporary local harness
at 2560x1440 and at about 969 px wide: `connected`, `stale`, `nonop`, `offline`,
`unauthorized`, `incompatible`, `timeout`, `disconnected`, `malformed`, and
`unavailable`.

- Every state showed the synthetic banner, zero controls in `.service-page`, and
  no horizontal overflow.
- Disconnected-class states showed `NO LIVE DATA` with no capability or
  heartbeat data.
- `connected` showed operational Yes, state ready, lock held, capabilities not
  approved and not implemented, and `Live controls locked`.
- `stale` showed operational No. `nonop` showed connected and read-only with
  `crash_loop_stopped`, lock none, and operational No.
- The narrow layout stacked without overflow. The banner wrapped to two lines;
  this is a harness-only artifact.

The temporary harness server and its files were removed. No live service was
queried by the review.

## 5. Implemented, proposed, and deferred

- **Implemented and compiled:**
  - shutdown/health ownership fix and bound-socket cleanup;
  - dedicated management socket boundary, directory validation, and ACL helper
    linked into the service candidate;
  - read-only Command Center Rust client with exact peer checks, strict typed
    protocol parsing, deadlines, staleness, and explicit states;
  - Conversation Service UI module with disconnected and stale handling.
- **Implemented and tested offline:** all tests and qualification commands in
  the table above.
- **Implemented and verified offline in review:** signed external client-pin
  manifest loading per connection, generation guard, symlink-safe ACL helper,
  stale socket preparation, and the offline manifest helper tool.
- **Not activated / deferred to supervised approval:**
  - real ACL application on `/private/tmp/com.aegis.conversation.502` and its
    socket;
  - a service build compiled with a production `AEGIS_CLIENT_PIN_PUBLIC_KEY`
    (the review key is ephemeral);
  - installation of a signed `approved-clients.json` in the UID 502 support
    directory;
  - a Command Center build with `AEGIS_SERVICE_CDHASH_PIN` set to the installed
    service CDHash;
  - live UID 501 to UID 502 management query, real service stop/start/crash
    evidence for the Phase 5.3 candidate, and UI review with a real service.
- **Unchanged:** sender authorization, replay protection, exact CDHash pins,
  listener lock behavior, kill switch path, capability allowlist (empty), and
  DNS/network posture (no network interface added).

## 6. Supervised qualification procedure (not yet run)

> Corrected December 18, 2026: section 8 records the first supervised
> cross-UID failure and requires read-only access to the peer application
> binaries for dynamic code verification. Follow the additions in section 8.5
> and the recovery procedure in section 8.6 together with this section.

Keep the Crimson kill switch active
(`/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled`).
Do not edit TCC, trust settings, the keychain, or the installed app by force.
Stop on any failed check.

Build order: operator keypair, then the service with the public key, then the
Command Center with the service CDHash pin, then the manifest signed with the
Command Center CDHash. To rotate the Command Center later, only a new manifest
generation is needed.

1. **UID 501 — generate the deployment pin keypair.**
   ```sh
   sh native/messaging-native/synthetic-ai/qualification/client-pin-manifest.sh \
     generate-keypair <private-key-file> <public-key-file>
   ```
   Store the private key in operator custody, never in the repository. Keep it
   for rotation and rollback.
2. **UID 501 — build a Phase 5.3 service candidate with stable signing.**
   Use `stage.sh --conversation-candidate` with
   `AEGIS_SIGN_IDENTITY='AEGIS Development'`,
   `AEGIS_SIGN_FINGERPRINT='354594A91293C355EEBAE71032F06735805C34D4'`,
   `AEGIS_APP_IDENTIFIER='com.aegis.conversation.service'`, and
   `AEGIS_CLIENT_PIN_PUBLIC_KEY="$(cat public.key)"`. Confirm self-test PASS,
   `CLIENT_PIN_KEY_CONFIGURED=1`, the same designated requirement, and record
   the exact app CDHash. Record the current installed CDHash for rollback.
3. **UID 501 — build the Command Center with the service pin.**
   Run `AEGIS_SERVICE_CDHASH_PIN='<service CDHash>' npm run tauri build --
   --debug --bundles app`, then sign the app with identifier
   `com.aegis.commandcenter` under `AEGIS Development`. Record the exact app
   CDHash with `/usr/bin/codesign -dvvv`.
4. **UID 501 — sign and verify manifest generation 1.**
   ```sh
   sh native/messaging-native/synthetic-ai/qualification/client-pin-manifest.sh \
     sign-manifest <private-key-file> 1 '<command-center-cdhash>' <manifest-file>
   sh native/messaging-native/synthetic-ai/qualification/client-pin-manifest.sh \
     verify-manifest "$(cat public.key)" <manifest-file>
   ```
   Transfer the manifest as data through the Phase 5.2 inbox. UID 502 checks
   the SHA-256, then installs it with `install -m 0600` as
   `$HOME/Library/AEGIS Conversation Service/approved-clients.json`. Keep the
   directory `0700` and the file to one link. Never run a UID 501 script as
   UID 502.
5. **UID 502 — install and verify the candidate using the Phase 5.2 secure
   transfer steps.** Verify strict signature, stable requirement, recorded
   CDHash, and manifest presence. Run the no-send preflight again without
   changing permissions. Confirm the LaunchAgent still does not start after
   bootstrap. After
   `launchctl kickstart -p gui/502/com.aegis.conversation.service`, verify
   health shows ready and `listenerLock=held`, and the manifest was accepted.
   Verify the socket boundary:
   ```sh
   /bin/ls -lde "$HOME/Library/AEGIS Conversation Service" 2>/dev/null || true
   /bin/ls -lde /private/tmp/com.aegis.conversation.502
   /bin/ls -lde /private/tmp/com.aegis.conversation.502/management.sock
   ```
   Expected: directory owner UID 502, mode `0700`, ACL only
   `user:exampleuser allow search`; socket owner UID 502, mode `0600`, ACL only
   `user:exampleuser allow write`. Also confirm `health.json` and
   `approved-clients.json` stay private to UID 502. Run the Command Center as
   UID 501. Verify connected status, current heartbeat, capability list,
   disabled/not-approved capabilities, recovery fields, and locked controls.
   Kill the service and confirm the UI clears live data and reports
   offline/stale. Restart and confirm reconnection.
6. **UID 502 — stop and check corrected health.**
   Send SIGTERM with `launchctl kill SIGTERM gui/502/com.aegis.conversation.service`.
   Check exit 0, socket removed, recovery ledger empty, and `health.json`
   showing `state=stopped` and `listenerLock=none`. Check that a stale or
   removed service is shown as offline/stale by the UI, never operational.
7. **Rotation and rollback.**
   - Rotation: sign a higher generation with the same key, verify, then
     replace `approved-clients.json` in one atomic step under UID 502. The
     service reloads the manifest per connection and accepts the higher
     generation without a restart.
   - Rollback without restart: a lower generation is refused while the service
     runs with `pin_generation_rollback`.
   - Rollback with restart: stop the service with
     `launchctl kill SIGTERM gui/502/com.aegis.conversation.service`, wait for
     `state=stopped`, install the lower generation, then run
     `launchctl kickstart -p gui/502/com.aegis.conversation.service`. The
     restarted service accepts the lower generation.
   - Missing, invalid, or tampered manifest: the service stays up and denies
     every peer with `pin_configuration_invalid`. Delete nothing to bypass this.
   - App rollback: stop the job, boot out the LaunchAgent, and restore the
     previously qualified service app at the permanent path. Keep the kill
     switch active. Remove only the dedicated socket directory after the
     service is stopped. Do not alter TCC, trust, or keychain state.

## 7. Remaining blockers

- The live Phase 5.3 management connection is not verified. It requires the
  supervised ACL boundary and manifest install, a production keypair compiled
  into the service, an exact service CDHash pin in the Command Center build,
  and a real UID 501 to UID 502 test.
- Without a valid signed manifest at the support path, the service denies every
  management peer with `pin_configuration_invalid`. This is the intended
  default.
- No approved service CDHash is configured for the Command Center by default;
  the client fails closed as `unauthorized` until `AEGIS_SERVICE_CDHASH_PIN` is
  supplied in a qualified build.
- Review artifacts are debug qualification builds and are not installed. The
  review keypair is ephemeral and is not production custody.
- Live Crimson Hub provider refresh, capability activation, and any control
  command remain unimplemented and require separate review. This phase adds no
  live control and no activation path.

## 8. Supervised cross-UID failure evidence and remediation (December 18, 2026)

This section records the first supervised cross-UID integration attempt and the
fixes made after it. Nothing in the installed deployment was changed during
this work. The service stayed stopped, Crimson stayed disabled, and no ACL,
LaunchAgent, manifest, app, trust setting or keychain item was changed. The
base for these fixes is commit `0ebf320`.

### 8.1 Operator-provided failure evidence

- Production service CDHash: `5eb15347fc6e7b1ca1b5cc804e6a8de6db97a48f`.
- Production Command Center CDHash: `52b93ac4e6efaac78b9fc21bd82ead2bade3db14`.
- The signed client-pin manifest was generation 1, authorized the exact
  Command Center CDHash, and the installed manifest hash matched.
- The service started as UID 502 and reported ready. The socket directory was
  owner-only with one UID 501 search ACL. The socket was owner-only with one
  UID 501 write ACL.
- The signed Command Center launched as UID 501. Its Conversation Service
  module reported `unauthorized / peer_signature_mismatch`.
- Static signature verification passed for both applications.
- The service log repeated `event=management result=denied reason=unauthorized_peer`.
  Abnormal recovery launches followed at attempts 2, 3, 4 and 5 with backoffs
  1000, 2000, 4000 and 8000 ms. Attempt 6 stopped the crash loop.
- Final state: service not running, health `crash_loop_stopped`,
  `listenerLock=none`, five launches retained in the recovery ledger, stale
  management socket present, no listener lock held, no matching crash report in
  the initial diagnostic listing, Crimson disabled.

These are operator-provided results and stay recorded as evidence. The failure
mechanism in 8.2 was reproduced locally; the exact termination cause is still
unconfirmed.

### 8.2 Peer authentication diagnosis and fix

Both implementations collapsed several stages into one boolean or fixed
denial: `getsockopt(LOCAL_PEERTOKEN)`, audit-token validation, CoreFoundation
object creation, `SecCodeCopyGuestWithAttributes`,
`SecRequirementCreateWithString` and `SecCodeCheckValidity`.

SDK and implementation checks:

- The installed macOS 27.2 SDK headers match `SOL_LOCAL = 0`,
  `LOCAL_PEERTOKEN = 0x006`, `sizeof(audit_token_t) = 32` and
  `kCFStringEncodingUTF8 = 0x08000100`.
- The Rust FFI parameter order matches the SDK declarations
  (`SecCodeCopyGuestWithAttributes(host, attributes, flags, &guest)`,
  `SecRequirementCreateWithString(text, flags, &requirement)`,
  `SecCodeCheckValidity(code, flags, requirement)`). Names and types were
  corrected to match the headers.
- A temporary signed-process harness showed the working mechanism in both
  languages: same-account signed peers verified each other, and a wrong pin
  failed at the requirement stage with OSStatus `-67050` (`errSecCSReqFailed`).
- A peer executable that the validating process cannot read failed at
  `SecCodeCopyGuestWithAttributes` with OSStatus `100013`
  (`UNIX[Permission denied]`) in both the Swift and Rust paths. A peer in an
  unsearchable directory failed the same way.
- Earlier cross-account fixtures recorded the same requirement:
  `native/messaging-native/synthetic-ai/ipc/README.md` grants the validating
  account `read,readextattr` on the other peer executable for dynamic code
  verification. The Phase 5.3 deployment steps granted only socket search and
  write, not read access to either application.
- In this workspace, `/Users/AEGISaegis/Applications` is mode `0700` owned by
  UID 502. UID 501 therefore cannot traverse to the service executable, so
  client verification of the service fails at `guest_lookup` with `100013`.
  The review Command Center path `.build/phase53-review-artifacts` is mode
  `0700` owned by UID 501, which UID 502 cannot traverse. The actual installed
  Command Center path was not inspected. The operator can confirm both sides
  with the diagnostic fields and the access checks in 8.5.

No PID claim, executable-path-only check or weaker CDHash rule was added. Exact
CDHash verification, deny-all defaults and account isolation stay in force.

Implemented diagnostics:

- Swift `ServiceManagementPeer.evaluate` returns a fixed stage (`policy`,
  `peer_uid`, `peer_token`, `peer_token_length`, `guest_lookup`,
  `requirement_compile`, `validity`) plus OSStatus or errno where relevant.
  The service log adds `stage=`, `osstatus=` and `errno=`. The wire denial is
  unchanged (`unauthorized_peer`); no token, path or peer data is logged.
- Rust `verify_peer_cdhash` returns a typed failure with stage and OSStatus.
  New status fields are `failureSide`, `verificationStage` and `osStatus`.
  `failureSide` is `service_authentication` when this Command Center cannot
  verify the service process, and `client_authorization` when the service
  denies this client. The Conversation Service UI shows a different
  explanation for each side and displays the stage and OSStatus when present.
- New qualification harness `peer-auth-qualification.sh` and
  `PeerAuthFixture.swift` use independently signed real processes over
  temporary Unix-domain sockets. They test the production Swift and Rust
  verification paths.

### 8.3 Service connection lifecycle

The management handler was reviewed for early close, partial writes and
concurrent clients. The production termination cause is **not established**:
the retained logs show denials followed by abnormal exits, but no matching
crash report was available. SIGPIPE from writing to a disconnected peer is a
hypothesis, not a confirmed cause.

Hardening implemented:

- `ServiceAgent.run` ignores `SIGPIPE` process-wide before accepting.
- `ServiceManagementServer.configureConnection` requires `SO_NOSIGPIPE` and
  close-on-exec on each accepted socket. If setup fails, only that connection
  closes.
- Reads and writes use bounded deadlines, handle `EINTR`, `EAGAIN`,
  `EWOULDBLOCK`, `EPIPE`, `ECONNRESET` and `POLLNVAL`/`POLLHUP`, and never treat
  a stale or partial peer as a reason to stop the service.
- Accepted connections run on a bounded concurrent queue (8 slots), so a slow
  or partial client does not block a legitimate request. The accept loop is
  joined before the listener closes during shutdown.

Real-socket regression tests in `ServiceLifecycleTests.swift` cover: malformed,
unknown and oversized requests; a partial request followed by immediate close;
a partial request that stalls to the read deadline; repeated rejection and
immediate disconnect; deterministic writes to an already closed peer; five
fixed denial responses; concurrent clients with a slow partial client; a
successful request after all failures; denial log stage/OSStatus; and a final
check that the test process is still alive and serving. The test process does
not ignore SIGPIPE, so the per-socket protection is exercised.

### 8.4 Preflight process lifetime

Cause: a `--preflight-only` launch opened a normal window (Fixed Ping) or a
modal alert (Conversation Pilot) and stayed open indefinitely after the check
completed. Repeated `open -n` starts left eight old `AEGISMessaging
--preflight-only` processes running.

Fix in `Preflight.swift`, `MessagingApp.swift` and `PilotApp.swift`:

- Preflight-only lifetime is bounded by a 120-second hard cap from launch and
  a 30-second window after a completed check (the earlier deadline wins).
- Window close, Quit or alert dismissal still exits immediately.
- The permission-check workflow and its result display are unchanged. The hard
  cap also bounds wrong-account or never-run preflight launches.
- Deadline-policy regression checks are in `FixedPingTests.swift`.

### 8.5 Corrected supervised deployment steps

Follow section 6 with these additions. Before starting the service:

1. **Make the peer application binaries readable by the validating account.**
   Security.framework must read the peer executable to validate its signature
   dynamically. Grant read-only access to the application bundle, never to
   home directories, support files, health data or the manifest.
   - As UID 502, grant UID 501 search on `~/Applications` and the app bundle
     directories, and read/readextattr on the service app bundle contents. Use
     ACLs only on the dedicated app, never on `~/Library`:
     ```sh
     app="$HOME/Applications/AEGIS Conversation Service.app"
     /bin/chmod +a 'user:exampleuser allow search' "$HOME/Applications"
     /bin/chmod +a 'user:exampleuser allow search' "$app"
     /bin/chmod -R +a 'user:exampleuser allow search,read,readextattr' "$app/Contents"
     ```
   - As UID 501, keep the Command Center in a path UID 502 can traverse and
     read. Prefer a fixed shared location such as
     `/Users/Shared/AEGIS Command Center.app` with mode `0750` group `staff`
     directories and `0755`/`0644` files (or `/Applications`), or grant the
     equivalent single-purpose read ACL to UID 502. Do not leave it under a
     `0700` build folder.
   - Verify from the other account before starting: UID 501 checks `test -r`
     on the service executable; UID 502 checks `test -r` on the Command Center
     executable from `codesign -dv --verbose=4`. Confirm no write access was
     granted and no support directory became readable.
2. **Read the diagnostic fields if verification fails.** A client-side failure
   reports `failureSide=service_authentication`, `verificationStage` and
   `osStatus`. `stage=guest_lookup` with `osStatus=100013` means the validating
   account cannot read the service executable. The service log records the
   same `stage=` and `osstatus=` for server-side denials. Stop and fix only the
   read access. Do not weaken the CDHash pin or disable verification.
3. The review artifacts in section 4.1 are not installed by this work.

### 8.6 Recovery from the retained crash ledger and stale socket

Do this only after a corrected candidate is installed and verified, under
supervised approval and with Crimson still disabled. Do not reset the ledger or
remove the stale socket during this fix work.

1. Confirm the service is stopped and no lock is held (UID 502):
   ```sh
   /bin/launchctl print gui/502/com.aegis.conversation.service
   /bin/cat "$HOME/Library/AEGIS Conversation Service/health.json"
   ```
   Expect no running process, `state` `crash_loop_stopped` and `listenerLock`
   `none`. Confirm no process holds
   `/private/tmp/com.aegis.conversation.502/management.sock` and record its
   type, owner UID 502, mode `0600` and device/inode.
2. Inspect the recovery ledger timestamps in
   `$HOME/Library/AEGIS Conversation Service/crash-recovery.json`. The service
   stops launching while five launches are inside the 600-second window. Wait
   until all five recorded timestamps are older than 600 seconds. Do not edit
   or delete the file to bypass the guard. If immediate recovery is required
   before the window expires, stop and obtain separate approval; archive the
   ledger file with the service stopped only as a reviewed manual step.
3. Install the corrected service app over the permanent path using section 6,
   then verify strict signature, stable requirement, recorded CDHash, the
   readable peer checks in 8.5 and the manifest. Keep the manifest and recovery
   ledger in place.
4. Start once with
   `launchctl kickstart -p gui/502/com.aegis.conversation.service`. The first
   allowed launch has no backoff. The corrected service validates the stale
   socket and removes it only if it is an owner-only UID 502 socket. Any other
   object is refused and left untouched; stop on `management_socket_unsafe`.
5. Verify `state=ready`, `listenerLock=held`, the socket boundary and ACLs, and
   that the Command Center shows connected against the correct account and
   CDHash. If verification fails, stop and use the `stage`/`osstatus` fields; do
   not bypass the pin.
6. Graceful stop with
   `launchctl kill SIGTERM gui/502/com.aegis.conversation.service` clears the
   recovery ledger and removes the socket only after the service is ready and
   running. Confirm `state=stopped`, `listenerLock=none`, an empty ledger and no
   socket path.
7. For a clean start after recovery, use `launchctl kickstart -p` again and
   verify ready. None of these recovery steps was run during this fix work.

### 8.7 Qualification results (December 18, 2026)

All commands ran as UID 501 with temporary artifacts. No installed deployment,
ACL, LaunchAgent, manifest or app was changed. Crimson stayed disabled.

| Command | Result |
| --- | --- |
| `sh .../peer-auth-qualification.sh` | Exit 0. Signed Swift server/client CDHashes `27ba9159e23b16c5253b71e0c426640959bb9dae` and `cfeb4c5b2bf9ef1c6f3568e76067fac80605cbbf` verify each other; differently signed control `cbc65a58d0f23566f0347f3fd7024bdcc7f53070` is denied; wrong pin fails at `stage=validity osstatus=-67050`; production Rust verifier accepts the signed peer, rejects wrong pin with `-67050` and rejects an unreadable peer at `guest_lookup` with `100013`. |
| `sh .../crimson-snapshot-tests.sh` | Exit 0; 312 PASS lines including real-socket disconnect, timeout, malformed, concurrent and post-failure success tests; `phase40a stage=self_test result=PASS`; test process stays alive. |
| `sh native/messaging-native/build.sh` | Exit 0; Fixed Ping tests including bounded preflight lifetime; signed build. |
| `sh .../stage.sh --conversation-candidate` | Exit 0; candidate self-test PASS; temporary stage removed. |
| `cargo test --locked --manifest-path src-tauri/Cargo.toml` | Exit 0; 22 passed, 0 failed, 1 ignored (signed-peer test run by the qualification script). |
| `cargo fmt --check` | Exit 0. |
| `npm run build` | Exit 0. |
| `node --test native/crimson-hour/test/*.test.mjs` | 43 passed, 0 failed. |
| `sh .../crimson-extended-qualification.sh --offline --runs 1` | Exit 0; 243 cases; reply/intent/date/teacher 1.0; fallback 9/9. |
| `sh .../pilot-offline.sh --console-tests` | Exit 0; final `PARTIAL` expected offline. |
| `sh .../service-launch-agent.sh` | Exit 0; plist lint PASS; not installed. |
| Temporary synthetic UI harness | Both unauthorized states reviewed: service authentication failure and client authorization denial show distinct explanations with stage/OSStatus, zero controls in `.service-page`, `NO LIVE DATA`, no horizontal overflow and no console errors. Temporary harness removed. |

### 8.8 Remaining uncertainty

- The actual installed Command Center path and its permissions were not
  inspected by the repository. The operator resolved read access in the
  supervised run recorded in 8.9.
- The exact cause of the abnormal service terminations is not established. The
  reviewed code already set `SO_NOSIGPIPE`; the product termination was not
  reproduced. The new process-wide ignore, mandatory per-socket setup, bounded
  concurrent handler and real-socket tests add defense in depth. If termination
  recurs, keep the service log and any crash report for diagnosis.
- Cross-UID authentication and sustained connectivity were verified live in
  the supervised December 18 run recorded in 8.9. The repository did not
  execute that run. The live Crimson provider remains unimplemented and
  inactive.

### 8.9 Supervised integration outcome (December 18, 2026)

The operator reports a successful supervised cross-account run after the
read-access correction in 8.5:

- Cross-account authentication succeeded between the UID 501 Command Center and
  the UID 502 service. Exact CDHash verification stayed enabled.
- Connectivity stayed up across sustained polling.
- A graceful shutdown stopped the service and cleared the recovery ledger.
- The Command Center showed the explicit offline state after shutdown. It did
  not show stale data as live.
- After a clean service restart, the Command Center reconnected automatically
  without an app restart.

These are operator-provided results. The repository did not execute a live
cross-account run during this documentation work. Crimson stayed disabled. The
live Crimson provider is not implemented or active. The implementation plan is
in `PHASE_5_4.md`.
