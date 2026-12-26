# AEGIS

AEGIS is a local macOS command center built with Tauri 2, React, TypeScript and Rust. The dashboard brings system readings, service status and customizable settings into one window. The repository also includes a standalone Swift voice assistant and browser tools for organizing school assignments.

## About this snapshot

This source snapshot comes from the unified integration branch. Earlier commit references and verification reports describe the original development environment. The standalone tools have separate setup requirements.

School domains and course IDs are examples. Keep the school integrations offline until you configure and review their origin checks. The native experiments assume specific local accounts, permissions and signing identities. Review those assumptions before running any staging scripts.

Run the school tests from the repository root with Node.js 24. Some integration tests require macOS access control lists and the configured local accounts (UIDs 501 and 502).

```sh
node --test native/schoology/test/*.test.mjs native/crimson-hour/test/*.test.mjs
```

For the desktop app, use macOS with Xcode command line tools, Node.js, npm and Rust. Run `npm ci` before starting the app. The Cargo configuration assumes a populated local dependency cache. On a fresh machine, fetch the locked dependencies first with `cargo --config net.offline=false fetch --locked --manifest-path src-tauri/Cargo.toml`.

## Run

From this repository root:

```sh
npm run tauri dev
```

Desktop app build (local debug bundle, no signing account required):

```sh
npm run tauri build -- --debug --bundles app
open .build/target/debug/bundle/macos/AEGIS.app
```

`npm run dev` alone opens the web frontend without native sensors and displays an explicit unavailable message. Do not expect browser previews to provide macOS readings.

## Working scope

- CPU average and per-logical-core load, RAM and root filesystem usage.
- Battery status and default-route network throughput, interface inventory.
- Up to 120 real CPU/RAM samples in a rolling in-memory graph.
- Searchable module palette (Cmd-K, Escape), keyboard navigation (Option-1–6).
- Persistent density and graph/network panel order preferences.
- Explicit unavailable/error states; no simulated values or GPU claims.

Planned: process monitoring, GPU collector research, file approval/indexing/search/previews, automation workflows and schedules, task queue/activity timeline, latency/loss/DNS/outage diagnostics, and in-app AI adapters. The corresponding module screens describe their status. The command palette also offers the approved read-only native commands described below.

## Development environment inspected November 4, 2026

Apple Silicon arm64; macOS 26.7.2; 16 GiB RAM. Node 24.22.0, npm 11.19.1, Rust/cargo 1.99.1 and Xcode Command Line Tools are installed. Claude Code and Codex executables were found; neither was invoked or authenticated. Existing node_modules and Cargo caches allowed offline builds. No installation was performed.

The inherited `src-tauri/target` symlink points to an external volume; it is ignored and left untouched. `.cargo/config.toml` directs builds to local `.build/target`, limits compilation to four jobs, and keeps Cargo offline. Run Cargo commands from this repository root. The Mac had about 14 GiB available before native compilation, so release artifacts and model downloads should not be added casually.

## Validation

```sh
npm run build
cargo test --locked --manifest-path src-tauri/Cargo.toml -- --nocapture
npm run tauri build -- --debug --bundles app
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for boundaries, limitations, and roadmap; [CONTRIBUTING.md](CONTRIBUTING.md) for agent worktree ownership; [AGENTS.md](AGENTS.md) for mandatory project constraints. This is a local development build, not a notarized distribution.

## Flight Recorder

The Flight Recorder stores events locally in `~/Library/Application Support/com.aegis.commandcenter/flight-recorder.sqlite3` (the Tauri application data directory). It records AEGIS startup and module navigation, default-route interface changes observed during telemetry sampling, and one CPU/RAM/disk snapshot at most every 60 seconds while the app is running. It does not watch all macOS applications or run in the background. The timeline supports message search, type and severity filters, and displays up to 200 matching events. Refresh retrieves newly recorded events.

Retention defaults to 30 days and 10,000 events. Settings are persisted; applying them permanently prunes older or excess events after confirmation. Retention also runs during event insertion. Database access uses the macOS `/usr/bin/sqlite3` executable with escaped SQL literals and no shell. Confirmed native command results are recorded as automation events. Database and retention errors are displayed, and telemetry errors may indicate a recording failure.

## Approved native commands

Open the command palette with Cmd-K and search for an approved diagnostic. Selecting a command shows its exact fixed executable and arguments; choose Confirm and run to execute. AEGIS reports output, success or failure, elapsed time, and any recording error. The Flight Recorder stores a UTF-8 excerpt of up to 4 KiB of actual output or the error, which may include local system information.

The allowlist contains default-route inspection, battery status, interface listing, three fixed CPU sysctls, swap usage, vm_stat, memory pressure, and AppleSmartBattery information. No custom executable, argument, shell, network probe, system mutation, or service control is exposed. Commands run one at a time, with a two-second deadline (three seconds for battery details), 256 KiB stdout cap and bounded stderr. Commands are local read-only diagnostics.

## Experimental cross-user battery test

An isolated, one-shot IPC experiment is documented in [native/cross-user](native/cross-user/README.md). It is not connected to Messages, AI inference, desktop control, or the main application.

Further identity, synthetic policy, and isolated fixture experiments are described in [the hardening notes](native/cross-user/HARDENING.md). They are not integrated into the cross-user battery service and do not authorize desktop control.

The completion follow-up adds a separate test-only SQLite admission ledger and ends the isolated fixture after native goal verification. Neither is connected to cross-user desktop control.

The disconnected, experimental iMessage ping experiment in `native/imessage-ping` is not part of the Command Center. It requires separately approved access under the dedicated AEGIS macOS account and has no desktop-control or AI capabilities; see its README for limitations.

The standalone [AEGIS Fixed Ping deployment](native/messaging-native/README.md) is verified under the dedicated UID 502 account for permissions, one authorized live reply, login startup, and Fast User Switching. Full reboot recovery was subsequently confirmed by the operator.

The offline developer console also routes `AEGIS ASK CRIMSON <date>` and recognized Crimson natural-language requests through a reusable typed lookup in [native/crimson-hour](native/crimson-hour/README.md). It uses fictional fixtures, the verified read-only prototype modules and fake delivery only. Enrollment wording returns a simulated preview marked not enrolled. It does not read the live portal, enroll, send a live message or call a model.

The Phase 4.0B candidate listener bundles the read-only Crimson snapshot provider and passes offline mock-transport self-tests after ad hoc staging signing. Phase 4.0C adds the capture contract, cross-account ACL and deployment preflight, and a supervised demonstration runbook; it does not deploy anything. Phase 5 adds the offline unified service core, capability kill switches, structured logging and health, stable local signing options, a read-only provider boundary and snapshot lifecycle expiration/backoff. A follow-up qualification verified the local `AEGIS Development` identity and built two signed candidates with permanent identifier `com.aegis.conversation.service`, different CDHashes and the same stable designated requirement; installation and live access remain unperformed. Phase 5.2 adds the prepared uninstalled UID 502 LaunchAgent configuration, service lifecycle/crash recovery/backoff, health reporting, read-only authenticated management interface, and an offline mock-provider refresh scheduler; no LaunchAgent was loaded and no listener was started. The operator reports a supervised deployment of CDHash `aea1ca114e5f14755b098d394a7a6da4d0375718` on December 17, 2026, including manual start, graceful stop, and one crash recovery; these are operator-provided results, not tests executed by the repository. Phase 5.3 fixes stopped health lock reporting, moves the management socket to a dedicated least-privilege directory with one search/write ACL for UID 501, and adds a read-only Command Center client and Conversation Service module with strict versioned responses, exact peer CDHash checks, stale/disconnected states, and locked live controls. The service reads a signed external client-pin manifest per connection, with an Ed25519 key compiled into the service, generation rollback refusal while running, and an empty deny-all fallback when the manifest is missing or invalid. The deployment-readiness review broke the reciprocal pin cycle, verified manifest rotation, tampering rejection, rollback, and independent signing offline, hardened the socket ACL helper, inspected every synthetic UI state, and built review artifacts that were not installed. A supervised cross-UID attempt on December 17, 2026 (service `5eb15347fc6e7b1ca1b5cc804e6a8de6db97a48f`, Command Center `52b93ac4e6efaac78b9fc21bd82ead2bade3db14`) failed dynamic peer verification with static signatures valid and repeated `unauthorized_peer` denials, then stopped in `crash_loop_stopped` after five recovery launches. A December 18 follow-up adds fixed verification stages and OSStatus diagnostics in Swift and Rust, distinct UI explanations for service authentication versus client authorization, bounded socket handling and real-socket resilience tests, bounded preflight-only lifetime, a signed-peer qualification harness, and corrected read-only application-bundle access and recovery steps in section 8 of `PHASE_5_3.md`. The service termination cause from the earlier failed attempt is not established. The operator reports a successful December 18 supervised cross-account run after the read-access correction: authentication held, connectivity stayed up, graceful shutdown cleared the recovery ledger, the UI showed the offline state, and it reconnected automatically after restart. The repository did not execute that live run. Real ACL application and manifest installation remain deferred to supervised approval, and the Crimson kill switch remains active. Phase 5.4A provides an offline-tested refresh engine. Phase 5.4B stages a disabled Chrome reader and service status integration for review; see [native/messaging-native/synthetic-ai/qualification/PHASE_5_4.md](native/messaging-native/synthetic-ai/qualification/PHASE_5_4.md). See [native/messaging-native/synthetic-ai/qualification/PHASE_4_0B.md](native/messaging-native/synthetic-ai/qualification/PHASE_4_0B.md), [native/messaging-native/synthetic-ai/qualification/PHASE_4_0C.md](native/messaging-native/synthetic-ai/qualification/PHASE_4_0C.md), [native/messaging-native/synthetic-ai/qualification/PHASE_5.md](native/messaging-native/synthetic-ai/qualification/PHASE_5.md), [native/messaging-native/synthetic-ai/qualification/PHASE_5_2.md](native/messaging-native/synthetic-ai/qualification/PHASE_5_2.md), [native/messaging-native/synthetic-ai/qualification/PHASE_5_3.md](native/messaging-native/synthetic-ai/qualification/PHASE_5_3.md) and [native/messaging-native/synthetic-ai/qualification/STABLE_SIGNING.md](native/messaging-native/synthetic-ai/qualification/STABLE_SIGNING.md).

[Bounded conversation context](native/messaging-native/synthetic-ai/qualification/PHASE_2_4.md) is verified in synthetic fixtures. The [signed opt-in pilot](native/messaging-native/synthetic-ai/qualification/PHASE_2_5.md) passed live PING but refused the first ASK. The earlier pilot was retired. Fixed Ping was absent at the latest process check and its UID 502 listener status needs manual verification. The revised pilot admits normal and warning memory pressure only. The signed timing build passed offline checks, including a combined tokenizer and guardian cleanup failure. It awaits its own UID 502 no-send preflight and deployment approval.

## Standalone voice core module

`native/voice-core` is a standalone, offline Swift voice assistant core. It provides continuous conversation context, macOS `say` responses, interruptible speech, "Hey AEGIS" wake phrase detection, real-time partial transcript processing, intent recognition with confidence scores, bounded in-memory history, low-power idle mode, and immediate stop/cancel commands. It needs no microphone permission from the app, no network, no model, and no external drive. It is not connected to the Tauri app or to `native/schoology/`. Run `bash native/voice-core/build.sh` for isolated tests and the `.build/voice-core/aegis-voice-core` harness. See `native/voice-core/README.md` for integration instructions and limits.

## Account status preview

Run `bash native/account-status/build.sh` to test and build the standalone, ad hoc signed
`.build/AEGIS Account Status.app`. Open a verified copy accessible to both accounts
in each session. UID 502 shares three application presence indicators while open.
UID 501 displays them and can also run the bundle executable with `--check`.
Close the publisher to stop. The viewer expires readings after 15 seconds.
This is a manual preview without login startup, remote control, or listener health verification.

## Phase 2.7 native management bridge

The standalone Phase 2.7 bridge is a signed native app with two roles in one
bundle. UID 502 runs the agent; UID 501 runs the manager. Both ends verify the
kernel UID and the exact code-signature CDHash over a private local Unix socket.
It provides live diagnostics, six approved diagnostic operations, typed service
controls tested only against disposable mocks, a dark management window, and a
prepared but unregistered login startup plan. Live service controls stay locked.

The staged app is `/Users/Shared/AEGIS-management-bridge.QfgASHhq/AEGIS Management Bridge.app`.
Open it once in AEGISaegis (UID 502), then open the same app in exampleuser
(UID 501). The agent keeps its private state under
`~/Library/AEGIS Management Bridge`. Build tests passed under UID 501 with
simulated fixtures; actual cross-account verification needs that single UID 502
session. See
[native/management-bridge/README.md](native/management-bridge/README.md) and
[native/management-bridge/PHASE_2_7.md](native/management-bridge/PHASE_2_7.md).

## AEGIS Voice preview (Mac, macOS 26+)

Run `bash native/schoology/voice/build.sh` then open
`native/schoology/voice/StartVoice.command` to copy the signed standalone app to
~/Applications and launch it. Quit the app before updating. The launcher backs up the known first build and refuses unknown builds.
It needs no external drive, Ollama, or API key. Start listening may download
Apple English speech assets and request microphone access. Try “that history
project, first source is a letter, second source is a speech, help me compare
them.” A partial match can open the configured World History course before
you finish. Use Stop to end capture, Clear to discard notes, or type instead.
Apple Intelligence must be available for drafts. Schoology needs an internet
connection and the right browser session.

Enable **Use World History page** to include the World History course page in
local answers. The reader prefers the existing AEGIS Schoology Chrome extension
and its `com.aegis.schoology` native messaging bridge. The extension extracts
structured assignments, deadlines, course folders, weekly agenda entries,
source links, and a bounded visible text excerpt from an existing World History
tab. It waits for the tab to finish loading, reuses existing Schoology tabs for
navigation, and rejects other pages. If the bridge is unavailable, the app falls
back to a read-only Chrome Accessibility read, which needs macOS Accessibility
access and is less reliable. Only
`https://example.schoology.com/course/1000000001` and its `/materials`,
`/assignments`, and `/agenda` pages are accepted. When page access is on and
both readers fail, the app shows the error and does not draft an answer. Click
**Read page** to preview or say “What does this page say?” after the course
loads. Expand Page excerpt to check the captured text. No linked file
retrieval, submission, or general desktop automation. Live recognition,
extension messaging, and model responses need verification on an unrestricted
Mac session.

### Manual bridge installation

1. Rebuild the Mac app: `bash native/schoology/voice/build.sh`.
2. Quit AEGIS Voice, then run `bash native/schoology/voice/StartVoice.command`.
3. Open `chrome://extensions`, turn on Developer mode, and click **Reload** for
   **AEGIS Schoology Reader**. If it is not listed, choose **Load unpacked** and
   select `native/schoology/chrome` in this repository.
4. Confirm that
   `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.aegis.schoology.json`
   exists. Its `allowed_origins` must contain the loaded extension's exact
   `chrome-extension://<id>/` origin. Its launcher must set
   `AEGIS_SCHOOLOGY_ORIGIN` to that same origin and run this repository's
   `native/schoology/chrome-host.mjs` with `/usr/local/bin/node`. If it already
   points to a launcher for this repository, no change is needed; reloading the
   extension starts the updated bridge. Otherwise update the launcher and
   manifest to the exact origin shown on `chrome://extensions`, then restart
   Chrome.
5. Open the World History course page in Chrome, enable **Use World History
   page** in AEGIS Voice, and click **Read page**. The extension reuses the open
   course tab instead of opening a duplicate.
