# AEGIS Manual Development Handoff

Snapshot: November 14, 2026. This document describes the observed environment and recorded tests, not a security certification. Paths and running processes can change; recheck before acting. AEGIS does **not** currently support remote desktop control or iMessage automation. Codex is not a runtime dependency for the prototypes described here.

## 1. Start here and preserve the baseline

The current development worktree is `/Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion`, branch `codex/cross-user-completion`. Its application baseline before this documentation commit is `073ec320e39edf6ded4b52fbc41f83b371b01662`; `git rev-parse HEAD` reports the current documentation commit. The shared Git directory belongs to `/Users/exampleuser/Projects/AEGIS/aegis-command-center/.git`; there was no configured remote in the audit. The original checkout is on `feat/verified-local-foundation` at `066a250`, not the current feature branch.

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
git status --short --branch
git rev-parse HEAD
git worktree list
git branch -vv
cat AGENTS.md
cat README.md ARCHITECTURE.md CONTRIBUTING.md
cat native/cross-user/README.md native/cross-user/HARDENING.md
cat native/computer-use/README.md
```

`AGENTS.md` and `CONTRIBUTING.md` remain the repository rules. The user has since explicitly authorized use of the already-installed local model, but has not authorized additional downloads or installations. Ask before installations, new model downloads, security-permission changes, persistent services, or destructive/external actions. No paid APIs or metered services, cloud inference, credential files, arbitrary shell control, Messages automation, or unattended changes to personal data. Local development may use ChatGPT for advice; neither ChatGPT nor Codex is an application runtime component.

Worktrees with important independent histories:

| Path under `/Users/exampleuser/Projects/AEGIS/` | Branch / commit at audit | Purpose |
| --- | --- | --- |
| `aegis-command-center` | `feat/verified-local-foundation`, `066a250` | Original checkout, shared Git metadata and `node_modules` |
| `aegis-cross-user-completion` | `codex/cross-user-completion`, baseline `073ec32` | Current isolated fixture completion and cross-user experiments |
| `aegis-cross-user-hardening` | `codex/cross-user-hardening`, `634f2cd` | Earlier fixture/identity experiments |
| `aegis-cross-user` | `codex/cross-user-ipc`, `f2410fd` | One-shot battery IPC experiment |
| `aegis-computer-use` | `codex/local-computer-use`, `cf5aa8e` | Separate standalone fixture line |
| `aegis-ai-4` | `fix/ai4-stale-plans`, `55f95de` | Later AI-4 acceptance/recovery line |
| `aegis-ai-3` | `codex/ai-3-explanations`, `5951507` | AI-3 explanation baseline |
| `aegis-local-ai` | `feat/local-ai-planner`, `6011ba6` | AI-2 plan baseline |
| `aegis-assistant` | `feat/assistant-local-workflows`, `2b6040d` | Earlier assistant workflows |
| `aegis-security-followup`, `aegis-security-hardening` | `5b2c849`, `1d8a284` | Security milestones |
| `aegis-flight-recorder`, `aegis-native-runner`, `aegis-runner-integration` | `cec690b`, `571ca22`, `363296c` | Earlier isolated milestones |

The latest cross-user and later AI/computer-use lines diverge at `066a250`; do not assume either contains all the other's features, merge automatically, reset branches, or delete worktrees. `git worktree list` also reports detached audit checkouts and three missing temporary registrations. The separate `/Users/exampleuser/Projects/playwright-prototype` repository is not integrated; it has an untracked security review. Preserve it. No cleanup was approved in the November 14 environment audit, which was delivered in the conversation and is **not** a checked-in report.

For future independent work, choose a fresh branch and exclusive worktree after checking existing names and ownership; do not let two people or agents edit the same worktree. A non-destructive example after agreeing the baseline:

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-command-center
git worktree add -b manual/my-task ../aegis-manual-my-task codex/cross-user-completion
```

Replace `my-task` with a unique name. A new worktree may need access to the already-existing `aegis-command-center/node_modules`; check first and ask before installing anything. Never delete or replace that shared directory. Cargo is configured offline in `.cargo/config.toml` and writes to `.build/target`; never follow, replace, or clean the original checkout's dangling `src-tauri/target` link to `/Volumes/AEGIS-CORE/Development/AEGIS-Rust-Target`.

## 2. Architecture and actual status

**Current Command Center branch.** Tauri 2 hosts a React/TypeScript frontend and Rust backend. The supported foundation includes real CPU, per-core CPU, memory, disk, battery and network telemetry, an in-memory history, command palette, bounded native read-only diagnostics, and a SQLite Flight Recorder. Availability is explicit; there is no fabricated GPU telemetry. This cross-user line descends from `066a250`, before the separate security-followup line: its earlier command confirmation and process supervision have known gaps. Do not assume the later backend authorization or process-group fixes are present. Other legacy source files may be retained but disconnected; verify the actual IPC registration and UI before calling any module supported. The app's default bundle ID is `com.aegis.commandcenter`; running its normal build can read or write `~/Library/Application Support/com.aegis.commandcenter/flight-recorder.sqlite3`. Treat that as production data and use a distinct bundle ID and app data directory for smoke tests.

**Separate AI line.** The AI-2/AI-3/AI-4 code exists in `aegis-local-ai`, `aegis-ai-3`, and `aegis-ai-4`, not as an integrated capability of this current cross-user branch. It uses localhost Ollama for bounded diagnostic planning and evidence-limited explanations, with backend validation, native approval, fixed diagnostic tools and separate task history on those branches. It is not unrestricted execution. The AI-4 acceptance report at `/Users/exampleuser/Projects/AEGIS/aegis-ai-4/AI4_ACCEPTANCE_REPORT.md` says **NO-GO for regular local use**; its self-review is not independent certification. A loopback server is not authenticated, and cancellation does not necessarily terminate server-side generation.

**Computer-use fixture.** `native/computer-use` is a standalone Swift test app, not integrated into Tauri or cross-user IPC. It captures only its own fixture window via ScreenCaptureKit, asks the existing local model for a strict decision, and can press only its own Accessibility button. Rust/Swift/native code—not model text—must enforce action boundaries. The new completion policy stops when the native goal check succeeds; a second model decision is not needed. One action maximum, size/time limits and cancellation checks exist. No general app selection, shell, typing, or browser control is implemented. Capture retries are bounded at three, but the underlying intermittent Accessibility/observation issue remains unresolved.

**Cross-user IPC.** `native/cross-user/battery_ipc.rs` is a manually started one-shot Unix-domain socket test with only a fixed battery request. Both ends check the kernel-reported peer UID. This works for one recorded two-account battery test but is only **account identity**, not application identity. The separate audit-token code, synthetic sender/approval policy, and SQLite admission-ledger experiment are not wired into that IPC or to GUI actions. They must not be treated as a production authorization boundary.

**iMessage and startup.** No listener, reply sender, remote task bridge, or AEGIS LaunchAgent is implemented. Apple's activation request was still pending in the supplied context; do not use live Messages until the user confirms activation and explicitly approves a reviewed implementation. A future design needs authenticated sender provenance—not message text alone—allowlisting, replay protection, target-bound native approval, durable privacy-preserving audit, rate limits, safe cancellation, and active-console/session verification. User approval is required before changing macOS privacy settings or installing a background service; neither component should run as root.

## 3. Source map

| Location | Role / caveat |
| --- | --- |
| `src/main.tsx`, `src/App.tsx`, `src/App.css` | React entry point and command-center UI |
| `src/modules/system/useTelemetry.ts` | Frontend telemetry subscription/polling |
| `src/modules/commands/CommandPalette.tsx` | Palette UI; backend enforcement must not rely on it alone |
| `src/modules/recorder/FlightRecorder.tsx` | Event timeline UI |
| `src-tauri/src/main.rs`, `src-tauri/src/lib.rs` | Native entry and actual IPC registration; inspect before assuming a file is connected |
| `src-tauri/src/telemetry.rs`, `hardware.rs`, `battery.rs` | Native measurements |
| `src-tauri/src/native_command.rs`, `command_palette.rs` | Narrow fixed diagnostics and palette integration on this baseline |
| `src-tauri/src/recorder.rs` | SQLite-backed Flight Recorder on this baseline |
| `src-tauri/tauri.conf.json`, `src-tauri/capabilities/default.json` | Tauri app ID, window, CSP and capabilities |
| `.cargo/config.toml`, `src-tauri/Cargo.toml`, `src-tauri/Cargo.lock` | Offline Cargo target and pinned Rust dependencies |
| `package.json`, `package-lock.json`, `vite.config.ts` | Frontend build and dev configuration |
| `native/computer-use/FixtureApp.swift` | Own-window capture, action and verification |
| `native/computer-use/Policy.swift`, `PolicyTests.swift` | Action schema, one-action limit, deterministic completion checks |
| `native/computer-use/LocalModel.swift` | Bounded local Ollama request; server identity is not authenticated |
| `native/computer-use/Info.plist`, `build.sh`, `deterministic_stub.py` | Isolated bundle, local build, model-free test stub |
| `native/cross-user/battery_ipc.rs` | UID-only one-shot battery protocol, **not** a GUI bridge |
| `native/cross-user/PeerIdentity.swift`, `PeerIdentityTests.swift` | Separate audit-token/code-hash experiment, not wired to IPC |
| `native/cross-user/Policy.swift`, `PolicyTests.swift` | Synthetic sender/scope/confirmation checks, not live authorization |
| `native/cross-user/AdmissionLedger.swift`, `AdmissionLedgerTests.swift` | Isolated SQLite replay/audit transaction experiment, not production path |
| `native/cross-user/HARDENING.md` | Exact scope, limitations and prior test results |

Several `src-tauri/src` files ending in `.before-*` or `.backup` are preserved legacy artifacts. Do not remove them without a scoped, approved cleanup. Reports are `/Users/exampleuser/Projects/AEGIS/audits/SECURITY_AUDIT.md`, `SECURITY_VERIFICATION_1d8a284.md`, and `SECURITY_VERIFICATION_5b2c849.md`. The later AI-4 report contains its own acceptance evidence and limitations. Historical audit conclusions apply to their named commits, not automatically to this divergent branch.

## 4. Build, test, and run safely

All commands below assume the current worktree unless a different `cd` is shown. No dependency installation is included. Avoid running two Vite dev servers on port 1420. Unit and build commands write only to this worktree's ignored build outputs; check the commands before running them.

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
node --version
npm --version
rustc --version
cargo --version
swift --version
ls -ld node_modules .cargo/config.toml
npm run build
cargo test --locked --manifest-path src-tauri/Cargo.toml
```

`npm run dev` serves a web preview without native telemetry; it is not a native smoke test. `npm run tauri dev` with the unmodified config uses the default application identifier and can touch the production database. Do not use that default for isolated verification. The following builds a separately identified debug app. It creates a test config only if the named file does not exist, and writes build artifacts; inspect the bundle identifier before opening. The unique ID gives it a separate application-support directory, but confirm actual paths and do not assume that arbitrary future code respects isolation.

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
mkdir -p .build
if [ -e .build/manual-handoff-isolated.json ]; then
  echo 'Config already exists; inspect it before proceeding.'
else
  printf '%s\n' '{"identifier":"com.aegis.commandcenter.manual-isolated","productName":"AEGIS Manual Isolated"}' > .build/manual-handoff-isolated.json
fi
cat .build/manual-handoff-isolated.json
```

Continue only if the displayed file contains exactly the isolated identifier and product name above. Then:

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
npm run tauri build -- --debug --bundles app --config .build/manual-handoff-isolated.json
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' '.build/target/debug/bundle/macos/AEGIS Manual Isolated.app/Contents/Info.plist'
```

Only after the printed identifier is exactly `com.aegis.commandcenter.manual-isolated`, launch with:

```sh
open '.build/target/debug/bundle/macos/AEGIS Manual Isolated.app'
```

If the expected path or identifier differs, stop and inspect the build output. This command is a new build recipe, not a claim that this exact manual bundle has already been smoke-tested. Native UI/IPC changes require the repository's native launch check and must use an isolated database.

### Swift fixture checks

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
mkdir -p .build/computer-use
swiftc -swift-version 5 native/computer-use/Policy.swift native/computer-use/PolicyTests.swift -o .build/computer-use/policy-tests
.build/computer-use/policy-tests
swiftc -typecheck native/computer-use/Policy.swift native/computer-use/LocalModel.swift native/computer-use/FixtureApp.swift -framework AppKit -framework ApplicationServices -framework CoreGraphics -framework ImageIO -framework ScreenCaptureKit
```

The existing test app is `.build/computer-use/AEGIS Completion Fixture.app`. If present and unchanged, `open '.build/computer-use/AEGIS Completion Fixture.app'` opens it; clicking **Start local fixture test** can send a screenshot of that fixture to the local Ollama endpoint and press its own button. Check the service and permissions first. `./native/computer-use/build.sh` rebuilds and ad-hoc-signs the fixture, potentially changing its code hash and invalidating macOS grants. Do not run it while preserving an existing granted build without understanding and approving that impact. The new app may require the user to approve Accessibility and Screen Recording again.

For a **model-free** fixture regression, the existing stub requires port 11434 to be free; do not stop another user's or unknown service without permission. In one Terminal:

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
lsof -nP -iTCP:11434 -sTCP:LISTEN
# Proceed only if no listener is present.
python3 native/computer-use/deterministic_stub.py
```

Within 90 seconds, start the test in a fresh fixture window. The stub supplies one predetermined fixture action and checks for an unexpected second request. A pass requires both the stub's success message and the app's `Verified: fixture action completed`. This is not a model test. The stub does not store screenshot data. It has no authentication; use only the isolated fixture and an otherwise free port.

### Peer, synthetic policy, SQLite ledger and battery tests

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
mkdir -p .build/cross-user
swiftc native/cross-user/PeerIdentity.swift native/cross-user/PeerIdentityTests.swift -framework Security -o .build/cross-user/peer-identity-tests
AEGIS_TEST_HASH=$(codesign -dv --verbose=4 .build/cross-user/peer-identity-tests 2>&1 | awk -F= '/^CDHash=/{print $2}')
test ${#AEGIS_TEST_HASH} -eq 40 && .build/cross-user/peer-identity-tests "$AEGIS_TEST_HASH"
swiftc native/cross-user/Policy.swift native/cross-user/PolicyTests.swift -o .build/cross-user/policy-tests
.build/cross-user/policy-tests
swiftc -swift-version 5 -D LEDGER_TESTS native/cross-user/AdmissionLedger.swift native/cross-user/AdmissionLedgerTests.swift -lsqlite3 -o .build/cross-user/ledger-tests
.build/cross-user/ledger-tests
rustc --edition=2024 --test native/cross-user/battery_ipc.rs -o .build/cross-user/battery-ipc-tests
.build/cross-user/battery-ipc-tests
rustc --edition=2024 native/cross-user/battery_ipc.rs -o .build/cross-user/battery-ipc
```

The ledger tests use a newly created private temporary directory and remove only their own test directory. Do not point the experimental ledger at a production database. Peer identity, synthetic confirmation and the ledger remain separate experiments.

### Repeating the actual cross-account battery test

This changes permissions on a **new temporary test directory and socket** under `/Users/Shared`; obtain the user's approval before doing so. It installs no service and reads no Messages. The recorded local UIDs were personal `501` and `AEGISaegis` `502`; recheck them. Run the server as the personal user and the client manually in Terminal signed into `AEGISaegis`. The server accepts one connection and expires after 180 seconds. UID alone does not identify an application; an unauthorized local connection can cause denial of service. Do not extend this protocol to GUI actions.

Personal account:

```sh
cd /Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion
id -u
id -u AEGISaegis
AEGIS_TEST_DIR=$(mktemp -d /Users/Shared/AEGIS-IPC.XXXXXXXX)
chmod 711 "$AEGIS_TEST_DIR"
printf 'Test socket: %s/battery.sock\n' "$AEGIS_TEST_DIR"
.build/cross-user/battery-ipc server "$AEGIS_TEST_DIR/battery.sock" 502
```

In the AEGIS account, substitute the exact printed directory for `PRINTED_DIRECTORY` and run:

```sh
/Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion/.build/cross-user/battery-ipc client PRINTED_DIRECTORY/battery.sock 501
```

If UIDs differ from 501/502, stop and use the observed values in the opposite endpoint arguments. A success requires the server to exit successfully and the client to display a real battery percentage. On completion or timeout the socket path is left behind; after verifying ownership and that no listener is running, remove only that exact temporary socket and its now-empty test directory with user approval. Never remove a broader directory or another user's socket.

## 5. Local Ollama configuration

The November 14 audit found Ollama `0.40.16` and the active local model directory:

`/Users/exampleuser/Projects/AEGIS/local-ai-evaluation/models`

The observed tags were `qwen3.5:9b` and `gpt-oss:20b`. `qwen3-vl:8b` was not installed; the earlier incomplete download was no longer present. Do not download it, delete blobs, or run `ollama pull` without explicit approval. The default `~/.ollama/models` is a dangling symlink to `/Volumes/AEGIS-CORE/AI-Models/Ollama`; do not modify the link or mount that volume as a troubleshooting shortcut.

Inspect a running service without generating a response:

```sh
lsof -nP -iTCP:11434 -sTCP:LISTEN
env OLLAMA_HOST=127.0.0.1:11434 /usr/local/bin/ollama list
env OLLAMA_HOST=127.0.0.1:11434 /usr/local/bin/ollama ps
```

At audit, the running server had `OLLAMA_MODELS` set to the evaluation path, `OLLAMA_HOST=127.0.0.1:11434`, `OLLAMA_NO_CLOUD=1`, and `OLLAMA_NOPRUNE=1`. Verify the configuration of any existing server before sending data; port ownership alone does not authenticate it. If no server is listening and local inference is authorized, start the already-installed server in a Terminal, using only this explicit local configuration:

```sh
env OLLAMA_MODELS=/Users/exampleuser/Projects/AEGIS/local-ai-evaluation/models \
  OLLAMA_HOST=127.0.0.1:11434 OLLAMA_NO_CLOUD=1 OLLAMA_NOPRUNE=1 \
  /usr/local/bin/ollama serve
```

Leave that Terminal open. Do not start a second server on an occupied port, alter another process, or configure billing. From another Terminal, a minimal **synthetic** local inference test with thinking disabled and a deadline is:

```sh
curl --fail --silent --show-error --max-time 90 \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen3.5:9b","prompt":"Return a short greeting.","stream":false,"think":false,"keep_alive":0}' \
  http://127.0.0.1:11434/api/generate
```

This sends only the example prompt but still depends on the correct local server. Never send sensitive screenshots or diagnostic text to an unverified local listener. The model may unload after requests; no model-provenance or service-authentication guarantee is implied.

## 6. Permissions and identity

During the November 14 audit, the personal account had Accessibility/device-control and Screen Recording enabled for three distinct ad-hoc-signed fixture bundles:

| Bundle ID | Exact bundle path |
| --- | --- |
| `com.aegis.computer-use-fixture.dev` | `/Users/exampleuser/Projects/AEGIS/aegis-computer-use/.build/computer-use/AEGIS Fixture.app` |
| `com.aegis.computer-use-hardening.dev` | `/Users/exampleuser/Projects/AEGIS/aegis-cross-user-hardening/.build/computer-use/AEGIS Fixture.app` |
| `com.aegis.computer-use-completion.dev` | `/Users/exampleuser/Projects/AEGIS/aegis-cross-user-completion/.build/computer-use/AEGIS Completion Fixture.app` |

A fourth generated `AEGIS Fixture.app` in the completion worktree shares the completion bundle ID but has a different hash; it was not the active completion app. Do not confuse or delete these entries. The OS permissions are broad even when fixture code is narrow. The personal account reported no valid code-signing identity. A rebuilt ad-hoc binary may have a different code hash, causing an old TCC record to be ineffective. Do not reset TCC globally. A user must explicitly approve and perform any permission change.

```sh
codesign -dv --verbose=4 '.build/computer-use/AEGIS Completion Fixture.app' 2>&1
codesign -dr - '.build/computer-use/AEGIS Completion Fixture.app' 2>&1
security find-identity -v -p codesigning
```

The AEGIS account's protected Library and launchd domain were inaccessible during the audit. Do not assume its permissions or services match the personal account; inspect them only from that account with its user's authorization. Do not inspect or change personal Messages or Apple Account settings.

## 7. Recorded verification and known failures

- Current-branch `npm run build` passed; Vite reported its existing large-chunk warning. Current-branch Cargo suite: **19 passed, 0 failed**. The standalone battery tests: **6 passed**. Fixture policy, synthetic sender policy, kernel audit-token identity experiment, and isolated SQLite replay/audit rollback tests passed in their recorded runs.
- One manual cross-account battery test passed: personal UID 501 hosted the one-shot listener, AEGIS UID 502 ran the client, the listener exited successfully, and the user confirmed the displayed battery percentage. This is not a cross-user GUI test or strong application-identity proof.
- Earlier local-model fixture: 1/3 complete; two rejected a duplicate model proposal after action. Completion follow-up: **2/3 complete** in about five and three seconds, with one model decision per successful run; one failed before action with `accessibility_target_unavailable`. No capture retry was observed, so capture reliability and retry effectiveness remain unproven. These were personal-session tests, not cross-user requests.
- The original fixture had intermittent pre-observation failures. Error categories have improved, but the root cause is not established. Fixture screenshots are sent only to its configured loopback endpoint, whose identity is not authenticated.
- The AI-4 report records a native approval, a separate rejection with no diagnostics, and persistence across restart in an isolated app/database. Other acceptance workflows used simulated test grants. Its **NO-GO** decision and remaining concerns still apply to that AI line.
- **Not tested or implemented:** authenticated cross-user GUI execution, durable integrated authorization/audit/replay, trusted iMessage sender provenance and live replies, general desktop control, automatic startup, independent security certification, and a reliable visual-model acceptance benchmark.

## 8. Prioritized next work

1. Reproduce the Accessibility-target failure with categorized, metadata-only diagnostics; check active console/session, TCC state, window visibility and bounded retry behavior. Do not log screen content, message text or credentials. Preserve the existing one-action limit and test cancellation, failed verification and no post-completion model request.
2. Design and independently review mutually authenticated process identity **and** peer UID on the same connection. Resolve trusted code-hash provisioning, ad-hoc rebuild rotation, executable ownership, descriptor delegation, injected code, endpoint substitution, and denial-of-service. A pinned hash test alone is not a secure cross-user controller.
3. Integrate durable replay protection, target-specific single-use native approval, and metadata-only admission/outcome audit atomically with failures handled closed. Harden SQLite paths, permissions, storage limits, retention and recovery before using real data. Synthetic booleans or the standalone ledger are not authorization.
4. Only then connect one narrowly scoped, explicitly approved harmless fixture action to IPC. Validate both accounts and the active personal console session, rejection/replay, cancellation, process death and a verified result returned to the AEGIS client. Do not expand tools based on model output alone.
5. After Apple activation and separate authorization, evaluate an officially supported Messages integration, sender provenance and allowlisting using synthetic messages first. Treat all message and website content as untrusted. Do not send live replies or access existing messages before approval.
6. Once reviewed and tested, prepare per-user non-root LaunchAgent definitions for approval. Confirm Fast User Switching, logged-out behavior, service start order, local model availability and recovery. Do not install background services automatically.

## 9. Recovery and troubleshooting

- Inspect first: `git status --short --branch`, `git diff`, `git log --oneline -10`, and `git worktree list`. Save or commit your own changes on a feature branch before experimenting. Do not use `git reset --hard`, force pushes, blanket cleans, or worktree pruning as routine recovery.
- If dependencies are missing, inspect the existing `node_modules` link, `package-lock.json`, Cargo cache and offline configuration. Ask before installing; do not delete the shared `aegis-command-center/node_modules`.
- If a build fails, leave `.build` and `src-tauri/target` untouched until you know which worktree and artifacts are involved. Fix the cause or build in a new exclusive worktree. A rebuild can replace an ad-hoc-signed fixture and invalidate its permission identity.
- If the model is unavailable, inspect `lsof`, `ollama list`, the explicit model-store path and the server environment; do not run a download or change `~/.ollama/models`. The currently audited `qwen3-vl:8b` partial was absent. Do not use model output as evidence of an actual measurement or action.
- If a fixture reports Accessibility or recording unavailable, compare its exact bundle path, `CFBundleIdentifier`, running executable and `codesign` hash to the user's System Settings entry. Ask before any permission change; do not reset system-wide privacy settings. The user can manually re-grant a specific app if appropriate.
- If capture or Accessibility fails, inspect the app's metadata-only events. For a **newly launched isolated test fixture**, `open --stderr "$PWD/.build/computer-use/manual-fixture.log" "$PWD/.build/computer-use/AEGIS Completion Fixture.app"` can capture its stderr; ensure it is not already running and do not overwrite an existing log. The fixture does not log screenshots. Never treat a failed run as a successful action.
- Preserve `~/Library/Application Support/com.aegis.commandcenter` and all isolated test databases. Use a separate app identifier for experiments and back up data before any user-approved migration or retention change. Do not use production paths for ledger tests.
- For environment or security history, read the three reports in `/Users/exampleuser/Projects/AEGIS/audits/` and `/Users/exampleuser/Projects/AEGIS/aegis-ai-4/AI4_ACCEPTANCE_REPORT.md`. The November 14 environment audit was conversational; re-inventory rather than assuming PIDs, grants, or paths are unchanged.
