# Phase 2.7 evidence and handoff

## Corrective patch after UID 502 verification failure

The first live launch in `AEGISaegis` (UID 502) refused startup. The agent
identified UID 502 correctly, but `~/Library/Application Support` was owned by
`root:staff` with mode `0755`, so the old state directory could not be created.
No bridge socket, replay ledger, or manager connection was created.

The corrective patch:

- uses the dedicated user-owned state directory
  `~/Library/AEGIS Management Bridge` (owner UID 502, mode `0700`);
- keeps the state lock, SQLite replay ledger schema, atomic admission,
  duplicate refusal, retention, size cap, sidecar refusal, and identity checks;
- keeps mutual UID and code-signature checks, socket ACL and permission checks,
  request bounds, deadlines, and locked service controls unchanged;
- adds cause-specific local startup errors with path, reason, and POSIX or
  SQLite code, while protocol responses stay sanitized;
- changes no system permissions, requires no administrator rights, starts no
  live service, and registers no login startup.

The old `Application Support` path is not used or migrated because the failed
startup created no ledger or other state there.

## Scope and base

- Worktree: `/Users/exampleuser/Projects/AEGIS/aegis-command-center/.build/phase27-bridge`
- Branch: `feat/phase27-management-bridge`
- Base commit: `0a2fc369728d10784be95c602971e4caa1a266c2` (Phase 2.6 plus verified account-status work)
- Existing checkouts and deployments were not modified.
- No paid API, dependency installation, model download or inference, live
  iMessage send, privacy change, listener replacement, destructive action, or
  deployment was performed.

## Build and bridge tests

Command:

```sh
bash native/management-bridge/build.sh --preview
```

Result:

- Bridge tests (corrective build): **221 passed, 0 failed**.
- C ACL helper compiled with `-Wall -Wextra -Werror`.
- App bundle identifier: `com.aegis.management-bridge`.
- App signature: ad hoc, `codesign --verify --deep --strict` passed.
- App CDHash: `b8aaf55384a594658415a93c2af093237b072658`.
- `Info.plist`: `plutil -lint` passed.
- Prepared startup plan: `plutil -lint` passed.
- Five static preview PNGs rendered under `.build/management-bridge/preview/`.
- Test log: `.build/management-bridge/bridge-tests.log`.

Test coverage by requirement:

| Requirement | Covered checks |
| --- | --- |
| Authentication failure | Differently signed probe rejected on real socket; wrong pin rejected; rejected probe executes no request; valid peer recovers |
| Incorrect UID | Current UID policy; rejecting agent policy under UID 501; wrong expected peer UID refused before connect; server configured for UID 502 refuses actual UID 501 peer and executes nothing |
| Replay refusal | Duplicate request ID, duplicate nonce with new request ID, no second execution, refusal persists across agent restart |
| Malformed requests | Garbage, bad magic, unknown operation, bad nonce, extra line, CRLF, invalid UTF-8, oversized frame, overflowing timestamp; server recovers |
| Timeout | Server read timeout closes incomplete frame; client response deadline; timed-out request executes at most once; stays admitted and cannot replay; agent recovers |
| Stale heartbeat | Fresh within limit; stale past limit; timeout maps to stale; recovery clears stale state |
| Disconnected endpoints | Missing socket returns unavailable; manager session reports disconnected endpoint; recovery after agent restart |
| Unavailable services | Mock unavailable service refuses; missing listener state is unavailable; status marks it; locked controller returns approval required |
| Recovery | Mock failure then recovery; connection recovery after restart; agent recovery after malformed frame, timeout, and replay |
| UI state retention | Manager navigation keeps the selected page across snapshot updates and state resets |
| Request accounting | An incomplete pre-request connection records timeout without counting as an answered request; a real request increments the count |
| State directory and startup errors | Dedicated `~/Library/AEGIS Management Bridge` path; private creation and missing-parent creation; cause-specific errors for permission denied, wrong mode, symlink, busy lock, SQLite sidecar, agent startup, and unsafe socket path |

All bridge tests are same-account simulated fixtures under UID 501. They use
temporary Unix sockets, a differently signed probe for signature rejection, and
disposable in-memory mock services. They are not actual UID 501 -> UID 502
verification.

## Native UI checks

- Rendered all five views through a hosted AppKit window: overview, diagnostics,
  services, activity, and agent. Visual inspection covered dark theme, status
  cards, readiness, diagnostic controls, activity history, disabled service
  controls, startup plan, and agent policy panel. Manager and agent previews
  both carry an explicit design-preview label.
- UID 501 manager smoke launch on the corrected staged app:
  `UI_SMOKE_OK role=manager phase=unavailable`, exit 0. This launched the real
  signed manager window with no agent present, so unavailable state was honest.
- Role mismatch smoke run: `--agent --ui-smoke` as UID 501 printed
  `BRIDGE_START_FAILED Agent role requires AEGISaegis (UID 502)...` and
  `UI_SMOKE_FAILED startup_refused`, exit 1.
- Unknown argument check: exit 2 with fixed usage text.
- Actual UID 502 agent window launch is not yet done with this corrective
  build. The app image and preview were checked, but actual cross-account
  operation needs the manual session.

## Existing regression checks

| Command | Result |
| --- | --- |
| `npm run build` (existing parent `node_modules/.bin` on PATH; no install) | PASS, TypeScript and Vite production build completed |
| `cargo fmt --manifest-path src-tauri/Cargo.toml -- --check` | PASS, empty output, exit 0 |
| `cargo test --locked --manifest-path src-tauri/Cargo.toml -- --nocapture` | PASS, 19 tests passed, 0 failed; doc tests 0 |
| `sh native/messaging-native/synthetic-ai/qualification/pilot-offline.sh --full` | PASS, fresh run `run-20261214T214009-95736`: 9 suites passed, 0 failed; static/simulation/regression READY; live deployment BLOCKED |
| `bash native/account-status/build.sh` | PASS, test passed, signed app verified |
| `sh native/messaging-native/build.sh` | PASS, existing native test suites passed, signed app built in a fresh private build directory |
| `bash native/management-bridge/build.sh --preview` (corrective build) | PASS, 221 bridge checks passed; signed app and previews rebuilt |

The corrective patch changed only `native/management-bridge` source and related
docs. The npm, Cargo, pilot-offline, account-status, and messaging-native rows
were run on the same base commit before the corrective patch; they were not
rerun after it. The corrective rebuild reran the management-bridge suite, UI
smoke checks, and staging.

The Phase 2.6 orchestration suites were: diagnostics-parser 15, readiness-parser
16, dashboard-parser 7, orchestrator-parser 6, console 17, route-suites 10,
signed-mock PASS (check count unknown by design), signed-log-parse 1, and
readiness-report PASS.

The Cargo build used local `.build/target` as configured. No packages or model
files were downloaded.

## Staged signed app

Command:

```sh
bash native/management-bridge/stage.sh
```

Stage (corrective build):

- Directory: `/Users/Shared/AEGIS-management-bridge.QfgASHhq`
- App: `/Users/Shared/AEGIS-management-bridge.QfgASHhq/AEGIS Management Bridge.app`
- Instructions: `/Users/Shared/AEGIS-management-bridge.QfgASHhq/START-HERE.txt`
- Owner: UID 501, group `staff`, directory mode `0750`.
- Group `staff` includes UID 502. App files are group-readable and
  group-executable only.
- Signature rechecked after staging with `codesign --verify --deep --strict`.
- CDHash: `b8aaf55384a594658415a93c2af093237b072658`.
- The earlier stage `/Users/Shared/AEGIS-management-bridge.IsynULaL` is
  superseded and must not be used.

## Remaining manual step: one UID 502 session

The only manual step is the actual cross-account launch that this process cannot
perform:

1. In `AEGISaegis` (UID 502), open
   `/Users/Shared/AEGIS-management-bridge.QfgASHhq/AEGIS Management Bridge.app`.
   Check `Bridge Agent · UID 502` and `LISTENING`.
2. Check that `~/Library/AEGIS Management Bridge` now exists, owned by
   `AEGISaegis` with mode `0700`, and contains `bridge.lock` and
   `admissions.sqlite3` with mode `0600`. If startup is refused, the window
   names the actual cause and path; capture that message.
3. In `exampleuser` (UID 501), open the same staged app. Check `CONNECTED`,
   a fresh heartbeat, and `AEGISaegis (UID 502)`.
4. Open Diagnostics and run `Verify account identity`, `Bridge self-test`,
   `Verify application signatures`, `Inspect listeners`, `Check readiness`, and
   `Sanitized diagnostic summary`. Check `PASS` or the honest unavailable or
   locked field. In particular, check `check_state` and `check_replay` pass.
5. Open Services. Check that both service cards show live controls disabled.
   Check that login startup shows `Prepared, not registered`.
6. Quit the agent from its app menu in UID 502. Check that the manager moves to
   `UNAVAILABLE`. Relaunch it and check that the manager recovers to `CONNECTED`.

Expected honest states: Fixed Ping listener may be `not_detected` or
`unavailable`; Conversation Pilot listener is `unavailable`; live controls are
locked; login startup is not registered; Fixed Ping signature may report
`verified_other_build` if the installed app is not the recorded build.

## Security decisions

- One signed build authenticates itself across accounts with exact CDHash self
  pinning. No writable pin file and no circular trust setup.
- Agent state is a dedicated folder directly under `~/Library`:
  `~/Library/AEGIS Management Bridge`. It requires owner UID 502 and mode
  `0700`; the lock and replay ledger require owner UID 502, mode `0600`, and
  one hard link. Startup failures report the actual failing check or POSIX
  cause locally without exposing paths or raw errors over the protocol.
- Socket directory grants UID 501 search only; socket grants UID 501 write only.
  Owner/mode/type/identities are checked at both endpoints.
- Replay admission is durable, atomic, bounded, and committed before execution.
  Unsafe state or SQLite sidecars fail closed.
- Live service controls are hard-locked in the live controller. Mocks are
  memory-only and cannot spawn processes.
- Application presence is informational only. Identity and readiness never use it.
- Startup is plan-only. No LaunchAgent is written or loaded.
- No external network interface exists. No credentials are stored.

## Files added or updated

- `native/management-bridge/bridge_acl.h`, `bridge_acl.c`
- `native/management-bridge/AuthenticatedTransport.swift` (vendored from `550369c`)
- `native/management-bridge/PeerIdentity.swift` (vendored from `550369c`, header comment changed)
- `native/management-bridge/BridgeIdentity.swift`
- `native/management-bridge/BridgeProtocol.swift`
- `native/management-bridge/BridgeStateStore.swift`
- `native/management-bridge/BridgeServices.swift`
- `native/management-bridge/BridgeDiagnostics.swift`
- `native/management-bridge/BridgeAgentServer.swift`
- `native/management-bridge/BridgeClient.swift`
- `native/management-bridge/BridgeManagerSession.swift`
- `native/management-bridge/BridgeManagerViewModel.swift`
- `native/management-bridge/LoginStartup.swift`
- `native/management-bridge/BridgeTheme.swift`
- `native/management-bridge/BridgeViews.swift`
- `native/management-bridge/BridgePreview.swift`
- `native/management-bridge/BridgeApp.swift`
- `native/management-bridge/main.swift`
- `native/management-bridge/BridgeTests.swift`
- `native/management-bridge/Info.plist`
- `native/management-bridge/build.sh`, `stage.sh`
- `native/management-bridge/README.md`, `PHASE_2_7.md`
- Root `README.md`, `ARCHITECTURE.md` added Phase 2.7 sections.

Build outputs, logs, previews, and stage copies are under ignored `.build/` or
the new `/Users/Shared` stage only.
