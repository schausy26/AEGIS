# Phase 5.2 — persistent service engineering

Status: implemented and tested offline only. No LaunchAgent was installed or
loaded, the installed application was not modified, no listener was started,
and no Messages, Crimson Hub, permission, trust, keychain, deployment or TCC
change was made. The Crimson kill switch remains active. The permanent service
capability allowlist is empty.

Base checkpoint: `f20d8a1` on `feat/crimson-imessage-lookup`.

Phase 5.3 follow-up: `PHASE_5_3.md` records the operator-provided supervised deployment evidence for CDHash `aea1ca114e5f14755b098d394a7a6da4d0375718`, fixes stopped health so `listenerLock` reflects release, and moves the management socket to `/private/tmp/com.aegis.conversation.502/management.sock` with a proposed least-privilege UID 501 ACL. The old private socket path described below is superseded; health and recovery files stay private in the UID 502 support directory.

Correction after `c917afd`: the host `launchd.plist(5)` manual says `KeepAlive`
and `KeepAlive.SuccessfulExit` imply `RunAtLoad`, which conflicts with the
manual-start boundary. The LaunchAgent now also sets
`KeepAlive.AfterInitialDemand=true`; the validator requires it and refuses
`SuccessfulExit` without it. The operator reports that the Phase 5.2 candidate
is installed under UID 502 and that all three preflight checks passed. This
correction did not reinstall or run the app, install or load a LaunchAgent, or
remove the kill switch.

## Architecture before and after

Before Phase 5.2:

```
Developer launches AEGIS Conversation Pilot.app with a GUI prompt
  -> PilotApp timer -> CheckedMessageSource -> SyntheticMessagingRoute
      -> ServiceRouter -> PilotCrimson
  -> no service lifecycle, crash bound, health file or management interface
Snapshot lifecycle helpers in snapshot.mjs/provider.mjs had no scheduler module
LaunchAgent was only an unregistered template in native/management-bridge
```

After Phase 5.2:

```
Reviewed UID 502 LaunchAgent (not installed)
  -> AEGISMessaging --service
      -> ServiceAgent
          -> ServiceRecoveryStore + ServiceRecovery (bounded crash budget,
             backoff 1s..30s, clean-stop reset)
          -> ServiceStartupGate
              -> UID 502 / AEGISaegis / fixed home / fixed app path
              -> ServiceCodeVerification (stable designated requirement)
              -> ServiceActivationPolicy (approved set empty; refuse flags)
              -> ProtectedState exclusive listener lock
          -> ServiceLifecycle state machine (starting/ready/stopping/stopped/
             refused/crash_loop_stopped)
          -> ServiceHealthStore (atomic 0600 health.json, 30s staleness)
          -> read-only management socket (0600, UID 501 + exact CDHash pin;
             deny-all until a command-center pin is approved)
          -> SIGTERM/SIGINT graceful stop, socket unlink, health stopped,
             crash budget reset, exit 0
      -> no live capability and no Messages polling are enabled

Offline refresh path:
  scheduler.mjs -> readProviderObservation -> provider.mjs (mock provider)
      -> snapshot.mjs validation/lifecycle -> caller atomic publication
```

Existing sender authorization, replay ledger, single-flight execution,
exact CDHash peer/server/guardian pins, kill switch and cross-account snapshot
checks are unchanged. Stable signing does not replace any exact CDHash pin.

## Workstream 1 — LaunchAgent configuration

Implemented in `ServiceLifecycle.swift` (`ServiceLaunchAgent`) and
`service-launch-agent.sh`:

- Label `com.aegis.conversation.service`, program
  `["/Users/AEGISaegis/Applications/AEGIS Conversation Service.app/Contents/MacOS/AEGISMessaging", "--service"]`.
- `RunAtLoad=false` for controlled start by the operator. The host
  `launchd.plist(5)` manual says `KeepAlive` implicitly implies `RunAtLoad`,
  and that `KeepAlive.SuccessfulExit` also implies `RunAtLoad`. Therefore
  `KeepAlive={"SuccessfulExit": false}` alone violates the manual-start
  boundary.
- `KeepAlive={"SuccessfulExit": false, "AfterInitialDemand": true}`.
  `AfterInitialDemand` is not documented in the host manual, but the installed
  `/sbin/launchd` binary accepts the key and Apple launchd source checks
  `needs_kickoff` before restart conditions. `AfterInitialDemand=true` defers
  keep-alive evaluation until the first demand (`launchctl kickstart`). Loading
  the job must not start it; after a deliberate start, abnormal exits restart
  with the existing app-level crash budget and throttle. `PathState` is not
  used. The operator must still confirm that the job did not start after
  `launchctl bootstrap` and before `launchctl kickstart`.
- `ThrottleInterval=10`; `ExitTimeOut=10`; `ProcessType=Background`;
  `LimitLoadToSessionType=Aqua`; `AbandonProcessGroup=false`; `Umask=077`;
  fixed working directory and log path under the service account; environment
  contains only a fixed `PATH`.
- `ServiceLaunchAgent.validate` rejects wrong label/program, an enabling
  argument, `RunAtLoad=true`, unconditional `KeepAlive`, `SuccessfulExit`
  without `AfterInitialDemand=true`, `AfterInitialDemand=false`, extra
  `KeepAlive` keys, short throttle, any capability variable
  (`AEGIS_CRIMSON_SNAPSHOT`, `AEGIS_LOCAL_INFERENCE`), unknown environment
  variables, unsafe umask, unsafe log path, unknown keys and a different
  executable path.
- `service-launch-agent.sh` writes and lints the plist in a review directory
  (default `.build/phase52-launch-agent/`). It never copies the plist into
  `~/Library/LaunchAgents` and never calls `launchctl`.
- Generated review plist:
  `.build/crimson-imessage/.build/phase52-launch-agent/com.aegis.conversation.service.plist`
  (`plutil -lint` OK, `LAUNCH_AGENT_INSTALLED=NO`). The script asserts and
  lints `RunAtLoad=false`, `KeepAlive:SuccessfulExit=false` and
  `KeepAlive:AfterInitialDemand=true`.

## Workstream 2 — lifecycle, crash recovery, health and management

Implemented in `ServiceAgent.swift`, `ServiceLifecycle.swift` and
`ServiceManagement.swift`:

- **Controlled startup:** `--service` requires UID/eUID 502, account
  `AEGISaegis`, fixed home, fixed installed executable path, the exact stable
  designated requirement
  `identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"`,
  no unapproved capability activation, and acquires the existing exclusive
  `listener.lock` through `ProtectedState`. A busy or unavailable lock refuses
  startup.
- **Bounded crash recovery and backoff:** launch times are stored in
  `~/Library/AEGIS Conversation Service/crash-recovery.json` (0600, validated).
  At most 5 launches in 600 seconds are allowed. Launch 1 has no delay; later
  launches wait 1s, 2s, 4s, 8s, capped at 30s. The sixth launch inside the
  window writes health `crash_loop_stopped` and exits 0 so launchd stops
  restarting until an operator clears the recovery file. A clean SIGTERM/SIGINT
  stop resets the budget.
- **Graceful shutdown:** SIGTERM and SIGINT request a clean stop. The agent
  stops acceptance, removes the management socket only when its device/inode
  still matches, writes `stopped` health, resets the crash budget and exits 0.
  `KeepAlive SuccessfulExit=false` restarts only after a deliberate start;
  `AfterInitialDemand=true` keeps the job from starting when the plist is
  loaded, and a clean exit stays stopped.
- **Health reporting:** `health.json` uses fixed keys only (version, label,
  identifier, state, reason, updatedAt, launchAttempt, listenerLock,
  capabilities, refresh status/failure count). Values pass the allowlisted
  token grammar or ISO 8601 timestamp check. Writes are temporary 0600 + fsync +
  rename; reads verify owner, mode, single link, size and stable bytes. A
  report older than 30 seconds is stale.
- **Management interface:** read-only commands only: `status`, `health`,
  `capabilities`. Requests are bounded JSON with only the `command` key and an
  exact allowlisted value. Responses have fixed shapes, no paths or request
  text, and stay under 2048 bytes. The socket is
  `~/Library/AEGIS Conversation Service/management.sock`, owner 502, mode 0600.
  A connecting peer must be UID 501 and match an exact lowercase 40-hex CDHash
  pin verified from the same-socket audit token. The default pin list is empty,
  so every peer is denied (`unconfigured` / `wrong_account` /
  `unauthorized_peer`) until a separately reviewed command-center pin is added.
- **No capability activation:** `ServiceActivationPolicy.approvedForPermanentService`
  is empty. An environment flag set to `1` reports `not_approved` and startup
  refuses it. Disabled capabilities report `disabled_by_default`; the
  unimplemented local capability stays `unimplemented`. The service agent does
  not start Messages polling or any live capability, and does not send a
  message.

## Workstream 3 — snapshot refresh scheduler

Implemented in `native/crimson-hour/scheduler.mjs`:

- `createRefreshScheduler({ read, publish, policy, now, state })` is a pure
  stepping scheduler around the existing `snapshot.mjs` lifecycle policy
  (60s interval, 30s base and 5min cap failure backoff, 5min freshness,
  last-known-good status).
- Each due tick reads one observation through the existing provider boundary
  (`readProviderObservation`, credential/unknown field rejection), validates
  the snapshot document, refuses a stale observation, checks the bounded UTF-8
  document size and passes the validated document and text to the caller's
  publish callback (so existing atomic `snapshot-export.mjs` publication can
  be reused).
- Provider errors, publish errors, stale observations and oversized output all
  record a failure and back off exponentially with the existing cap. A
  successful publish resets the failure count. No timers, network, browser,
  credential or live provider are present.
- Tests use only the offline `createMockPortalProvider` and a test publisher.

## Changed files

- `native/crimson-hour/scheduler.mjs` (new)
- `native/crimson-hour/test/scheduler.test.mjs` (new)
- `native/crimson-hour/README.md`
- `native/messaging-native/synthetic-ai/qualification/ServiceCore.swift`
- `native/messaging-native/synthetic-ai/qualification/ServiceLifecycle.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/ServiceManagement.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/ServiceAgent.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/ServiceCoreTests.swift`
- `native/messaging-native/synthetic-ai/qualification/ServiceLifecycleTests.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/PilotApp.swift`
- `native/messaging-native/synthetic-ai/qualification/stage.sh`
- `native/messaging-native/synthetic-ai/qualification/crimson-snapshot-tests.sh`
- `native/messaging-native/synthetic-ai/qualification/service-launch-agent.sh` (new)
- `native/messaging-native/synthetic-ai/qualification/PHASE_5_2.md` (new)
- `ARCHITECTURE.md`

## Test commands and results

| Command | Result |
| --- | --- |
| `node --test native/crimson-hour/test/*.test.mjs` | 43 passed, 0 failed (adds 5 scheduler tests with mock provider data, stale refusal, backoff cap and publish failure). |
| `sh native/messaging-native/synthetic-ai/qualification/crimson-snapshot-tests.sh` | Exit 0; all PASS; includes LaunchAgent `AfterInitialDemand` regression checks; `phase40a stage=self_test result=PASS`. |
| `sh native/messaging-native/synthetic-ai/qualification/stage.sh --conversation-candidate` | Exit 0; 266 PASS lines; `phase40b stage=candidate_selftest result=PASS`; ad hoc default unchanged; staged candidate `/Users/Shared/AEGIS-phase25.GSr6Qev6`. |
| Staged executable `--service` as UID 501 | Exit 1; `phase5 stage=service event=lifecycle state=refused reason=wrong_account`. |
| `sh native/messaging-native/synthetic-ai/qualification/service-launch-agent.sh` | Exit 0; `LAUNCH_AGENT_LINT=PASS`; `LAUNCH_AGENT_INSTALLED=NO`. |
| `sh native/messaging-native/synthetic-ai/qualification/stable-signing-qualification.sh` | Exit 0; both candidates self-test PASS, different CDHashes, same stable requirement; empty-HOME verification PASS; resource integrity PASS. New candidates: `/Users/Shared/AEGIS-phase25.YF8reDRf` (`d342f5fac70c719c3d7d87defc2f0ec630d549ea`) and `/Users/Shared/AEGIS-phase25.e5pzexsG` (`aea1ca114e5f14755b098d394a7a6da4d0375718`). |
| `sh .../crimson-extended-qualification.sh --offline --runs 1` | Exit 0; 243 cases; reply/intent/date/teacher 1.0; fallback 9/9. |
| `sh .../pilot-offline.sh --console-tests` | Exit 0; final `PARTIAL` expected for partial offline mode. |

The new tests cover startup failure states (wrong UID/eUID/user/home,
executable path, stable signature, unapproved capability, busy/unavailable
listener lock), lock contention, stale health and stale provider observations,
missing resources, disabled/unapproved capabilities, malformed recovery and
health files, symlink and writable-directory refusals, LaunchAgent validation,
graceful and abnormal lifecycle transitions, crash budget expiry and the sixth
launch stop, management peer authorization and request/response bounds.

## Security review findings

- No live listener, LaunchAgent installation/loading, Messages access, Crimson
  Hub access, credential use, permission, trust, keychain, TCC or installed-app
  change was made.
- Permanent service capability activation fails closed: the build-approved set
  is empty, so a flag or edited environment cannot enable Crimson; startup
  refuses an activation attempt. Existing exact CDHash pins and kill-switch
  paths are unchanged.
- The host launchd manual showed that `KeepAlive` and
  `KeepAlive.SuccessfulExit` imply `RunAtLoad`. The config now requires
  `KeepAlive.AfterInitialDemand=true` so keep-alive checks wait for a deliberate
  start. Because `AfterInitialDemand` is not in the host manual, the operator
  must verify no start after `launchctl bootstrap` and before `launchctl
  kickstart`.
- The LaunchAgent carries no capability variables, no shell, a fixed PATH, a
  private umask and a fixed installed executable path; validation rejects
  enabling arguments and unsafe environment values.
- The service holds the existing exclusive listener lock through
  `ProtectedState`, so a second instance or a live Fixed Ping listener blocks
  startup.
- Management is read-only and deny-all by default. Peer identity requires UID
  501 plus an exact CDHash from the same-socket audit token; no certificate
  trust fallback exists. Request fields, sizes and response shapes are fixed.
- Crash looping is bounded to five launches per ten minutes; the sixth writes a
  terminal health state and exits cleanly so launchd stops restarting.
- Health and recovery files are owner-only, reject symlinks and writable
  directories, and are written atomically. Health older than 30 seconds is
  reported stale.
- Live management socket behavior, real UID 502 startup, graceful shutdown and
  crash restart were not exercised because installing or running the service
  requires separate operator approval.
- The live authenticated Crimson Hub adapter and a command-center CDHash pin
  remain unimplemented and deferred.

## Implemented, tested, proposed and deferred

- **Implemented and compiled into the candidate app:** service agent entry
  (`--service`), startup gate, stable requirement verification, exclusive lock
  acquisition, lifecycle state machine, bounded crash recovery and backoff,
  health reporting, graceful signal shutdown, read-only authenticated
  management protocol and socket.
- **Implemented and tested offline:** all policies above, LaunchAgent
  configuration and validation, scheduler module with mock provider and
  lifecycle policies.
- **Proposed / not done:** command-center exact CDHash pin for the management
  interface; live provider adapter for the refresh scheduler; enabling any
  capability in the permanent build.
- **Deferred / not run:** updating the installed app at the permanent path,
  installing/loading the LaunchAgent, real UID 502 service start/stop,
  permission-persistence retest with the new candidate, and live Crimson or
  Messages activation.

## Operator instructions (supervised, not yet run)

Keep the Crimson kill switch active
(`/Users/AEGISaegis/Library/AEGIS Ping Runtime/crimson-snapshot.disabled`) and
keep all live listeners stopped until a separate activation review. Run each
block as the stated account. If any check fails, stop; do not edit TCC, trust
settings, keychain access or the installed app path.

### Secure transfer from UID 501 to UID 502

Treat files from UID 501 as untrusted data. Never run a UID 501-owned script,
helper or app under UID 502. Under UID 502, run only Apple-signed tools
(`/usr/bin/plutil`, `/usr/bin/codesign`, `/bin/cp`, `/usr/bin/ditto`,
`/usr/bin/shasum`, `/usr/bin/install`, `/bin/launchctl`) and the signed app
itself after verification.

1. **UID 502 — create a private drop box.**
   ```sh
   mkdir -m 0733 /Users/Shared/AEGIS-phase52-inbox
   ```
   The directory is owned by UID 502. UID 501 can write files into it but
   cannot list it. UID 501 creates each file with mode 0644 so UID 502 can read
   it. Remove the inbox after the transfer.
2. **UID 501 — generate the plist in your own review directory.**
   ```sh
   sh native/messaging-native/synthetic-ai/qualification/service-launch-agent.sh \
       --output "$HOME/Desktop/phase52-review"
   /usr/bin/shasum -a 256 "$HOME/Desktop/phase52-review/com.aegis.conversation.service.plist"
   cp "$HOME/Desktop/phase52-review/com.aegis.conversation.service.plist" \
       /Users/Shared/AEGIS-phase52-inbox/com.aegis.conversation.service.plist
   chmod 0644 /Users/Shared/AEGIS-phase52-inbox/com.aegis.conversation.service.plist
   ```
   Copy only the generated plist. Do not copy scripts or helper binaries.
3. **UID 502 — verify and install the plist as data.**
   Compare the SHA-256 with the value printed by UID 501. Then copy it into
   your own home, without executing it:
   ```sh
   /usr/bin/shasum -a 256 /Users/Shared/AEGIS-phase52-inbox/com.aegis.conversation.service.plist
   /usr/bin/install -m 0644 /Users/Shared/AEGIS-phase52-inbox/com.aegis.conversation.service.plist \
       "$HOME/Library/LaunchAgents/com.aegis.conversation.service.plist"
   /usr/bin/plutil -lint "$HOME/Library/LaunchAgents/com.aegis.conversation.service.plist"
   /usr/libexec/PlistBuddy -c 'Print :RunAtLoad' "$HOME/Library/LaunchAgents/com.aegis.conversation.service.plist"
   /usr/libexec/PlistBuddy -c 'Print :KeepAlive' "$HOME/Library/LaunchAgents/com.aegis.conversation.service.plist"
   ```
   Require `RunAtLoad` = false, `SuccessfulExit` = false,
   `AfterInitialDemand` = true. Do not load it yet.
4. **UID 502 — copy and verify a qualified app candidate as data.**
   Copy only the `.app` bundle from the qualified path in `/Users/Shared` into
   a 502-owned path. Do not run any script from the UID 501 candidate directory.
   For example:
   ```sh
   /usr/bin/ditto --norsrc --noextattr \
       /Users/Shared/AEGIS-phase25.<candidate>/AEGIS\ Conversation\ Service.app \
       "$HOME/Applications/AEGIS Conversation Service.app"
   chmod -R go-w "$HOME/Applications/AEGIS Conversation Service.app"
   ```
   Then run only Apple tools: verify strict signature, the exact stable
   requirement and the recorded CDHash. Run the no-send preflight again to
   confirm existing permissions still pass with no new prompt. Do not alter
   permissions. Record the old CDHash for rollback.

### Supervised deployment steps

1. **UID 501 — build and qualify a candidate for the new service code.**
   Run `sh native/messaging-native/synthetic-ai/qualification/stable-signing-qualification.sh`
   or `stage.sh --conversation-candidate` with
   `AEGIS_SIGN_IDENTITY='AEGIS Development'`,
   `AEGIS_SIGN_FINGERPRINT='354594A91293C355EEBAE71032F06735805C34D4'` and
   `AEGIS_APP_IDENTIFIER='com.aegis.conversation.service'`. Confirm selftest
   PASS, the same stable designated requirement and a new CDHash. Record the
   candidate path and CDHash. For the current candidate, the operator reports
   this is already done and the app is installed under UID 502.
2. **UID 502 — transfer, install and verify as in the secure transfer steps
   above.** Confirm the old installed CDHash and keep the old candidate for
   rollback. Verify strict signature and the exact stable requirement with
   `codesign --verify --deep --strict -R ...`. Run the no-send preflight again
   to confirm existing permissions still pass with no new prompt.
3. **UID 502 — review the received LaunchAgent plist and load it without
   starting the service.** Confirm label `com.aegis.conversation.service`,
   `ProgramArguments` ends with `--service`, `RunAtLoad=false`,
   `KeepAlive={"SuccessfulExit": false, "AfterInitialDemand": true}`,
   `ThrottleInterval=10`, environment contains only `PATH`, no
   `AEGIS_CRIMSON_SNAPSHOT`. Bootstrap the job:
   ```sh
   launchctl bootstrap gui/502 "$HOME/Library/LaunchAgents/com.aegis.conversation.service.plist"
   launchctl print gui/502/com.aegis.conversation.service
   tail -n 20 "$HOME/Library/Logs/AEGIS Conversation Service.log"
   ```
   **Stop if the job is running, has a nonzero run count, or the log shows a
   service start.** Loading must not start the service. If it did start, boot
   out the job and do not continue.
4. **UID 502 — controlled start.**
   Only after the check above passes:
   ```sh
   launchctl kickstart -p gui/502/com.aegis.conversation.service
   ```
   Check `launchctl print gui/502/com.aegis.conversation.service`, the service
   log `~/Library/Logs/AEGIS Conversation Service.log` for
   `phase5 stage=service event=lifecycle state=ready` and
   `event=management result=ready mode=read_only`, the health file
   `~/Library/AEGIS Conversation Service/health.json` showing
   `listenerLock=held`, `crimson.snapshot=disabled_by_default` and
   `local.inference=unimplemented`, and `stat` on
   `~/Library/AEGIS Conversation Service/management.sock` showing owner 502
   mode 0600. Confirm no message was sent and no Messages listener is active.
   The management socket denies all peers until a command-center CDHash pin is
   approved.
   For a supervised crash-recovery check, send SIGKILL to only the service
   PID and confirm launchd restarts it once within the throttle and the app
   crash budget still caps launches at 5 per 600 seconds. Do not run this
   check unattended.
5. **UID 502 — graceful stop.**
   ```sh
   launchctl kill SIGTERM gui/502/com.aegis.conversation.service
   launchctl print gui/502/com.aegis.conversation.service
   ```
   Expect exit 0, no restart (clean exit), socket removed, health state
   `stopped` and `crash-recovery.json` reset. To pause the service, repeat this
   stop. To unload it:
   `launchctl bootout gui/502/com.aegis.conversation.service`, then remove
   `~/Library/LaunchAgents/com.aegis.conversation.service.plist` and the
   transfer inbox `/Users/Shared/AEGIS-phase52-inbox`.
6. **Rollback.**
   Boot out the job and remove the plist. Select the previous qualified
   candidate (for example the candidate with CDHash
   `b2e15753706e34e5613adf14114fa51c968641ec`) and replace only the app at the
   same permanent path; the stable requirement stays valid, so permissions are
   not re-granted. Verify the recorded CDHash and requirement. If a crash loop
   stopped the service, remove only `~/Library/AEGIS Conversation Service/crash-recovery.json`
   after review; keep `health.json` as evidence. Never edit TCC or trust
   settings to force a result.

## Remaining blockers and next phase

- Supervised installation of the updated candidate, LaunchAgent load/start,
  real UID 502 health/socket/graceful-stop evidence and crash-restart evidence
  all remain unperformed and need operator approval.
- A command-center CDHash pin and its review are required before any management
  request can succeed.
- The refresh scheduler is tested offline with mock provider data only; no
  live provider adapter or live timer is wired into the service agent.
- Recommended next phase: supervised service deployment above, then a
  separately reviewed read-only command-center management client with an exact
  pin and a manual-session Crimson provider adapter behind the existing
  provider boundary.
