# AEGIS architecture

## Implemented foundation

React 19 + TypeScript renders a local Tauri 2 WebView; Rust owns native access. Vite builds bundled frontend assets. No application server, account, cloud service, or AI provider is used. Existing lockfiles are retained; no packages were installed for this milestone.

```
React App / module navigation / command palette / layout preferences
    ↓ typed invoke calls
Rust typed command boundary
    ├── telemetry.rs → sysinfo CPU, RAM, filesystem, interface counters
    ├── battery.rs → fixed pmset -g batt query
    ├── network_inventory.rs → sysinfo, fixed route/ifconfig queries
    ├── hardware.rs → fixed sysctl/ioreg queries (not yet shown in UI)
    └── memory_diagnostics.rs → fixed vm_stat/sysctl/memory_pressure queries
```

`src/modules/system/useTelemetry.ts` owns sequential sampling, cancellation, history, and error state. CPU/memory/disk/network are sampled approximately every two seconds plus query time. Battery/interface inventory refresh every eight cycles. Only complete CPU sample intervals are accepted. History contains up to 120 successful samples in memory. A failed core sample clears current values while retaining the historical graph and last success timestamp. Auxiliary failures clear their values and display their errors.

The dashboard supports compact/comfortable density and swapping network/graph columns; only these preferences use localStorage. Navigation uses Cmd/Ctrl-K, Escape, and Option-1 through Option-7. The app is designed for a 1320×860 window, with responsive stacking at narrower widths.

Filesystem values describe the root filesystem as reported by sysinfo, not a sum of APFS volumes. RAM is OS-reported used memory, not memory pressure. Network throughput covers the default-route interface only and does not prove internet access. GPU, thermal/fan telemetry, process tables, and logical-core type mapping are unavailable/planned. No estimates are substituted for missing measurements.

## Security boundary

The Flight Recorder adds narrow event-query, retention, and navigation commands, plus the original read-only telemetry commands. A single command-palette IPC endpoint maps exact IDs to ten native read-only diagnostic variants; input never supplies paths or arguments. No shell plugin, process management, service launch, Hammerspoon invocation, user file scanning, or AI inference command is reachable through this build. The recorder writes only its local SQLite database. The earlier prototype sources remain for review but are not compiled into the command registry. Plugin opener capability has been removed. CSP permits bundled assets and Tauri IPC, with inline styles for chart rendering; no remote origins are configured. No credentials are requested or persisted.

Tauri custom commands are explicitly registered and must enforce their own restrictions; core/plugin capabilities alone do not constrain their arguments. Native utilities use fixed executable paths and fixed arguments. Collector subprocesses are currently synchronous, an acknowledged limitation; move them to bounded blocking workers with deadlines before expanding collection.

## Next modules and contracts (planned, not implemented)

- **Persistence expansion:** add transactional migrations beyond version 1, task runs, approved roots, and metadata. Move database access to an in-process single-writer service with parameterized queries when an approved SQLite crate is available; no secrets.
- **Automation:** typed workflow registry with capability declarations, target-specific approval, queued/running/succeeded/failed/cancelled state, bounded concurrency, timeout/cancellation, structured logs, idempotent schedules. Playwright, Shortcuts, and optional Hammerspoon adapters remain inactive until installed/approved and reviewed. Never accept arbitrary shell commands.
- **AI:** provider-neutral adapter with capability/status discovery, cancellation, and explicit authorization per workflow. Claude Code/Codex are repository collaborators now. Officially supported existing entitlements only; no API availability inferred from Plus/Pro. Local adapter remains disabled until the hardware/permission decision.
- **Network:** explicit configured diagnostic targets; bounded latency/DNS probes, packet-loss windows, outage events and SQLite history. Obtain approval before sending externally consequential requests.
- **Knowledge:** native directory approval; canonical-root scope enforcement, symlink escape rejection, bounded metadata traversal with cancellation and permission errors, SQLite indexing, read-only previews. Mutation requires a separately approved exact operation.
- **Command center:** shared task queue and activity stream driven by persisted real events. Current palette navigates modules and runs explicitly confirmed fixed diagnostics. Expand layout customization beyond density and panel swap incrementally.

Introduce each adapter behind a narrow typed Rust command, test denial/error paths, then enable its UI. A mock must never appear as live telemetry.

## Reference basis

- [Tauri capabilities](https://v2.tauri.app/security/capabilities/) explains native command and plugin capability boundaries.
- [sysinfo CPU sampling](https://docs.rs/sysinfo/0.39.6/sysinfo/struct.System.html#method.refresh_cpu_usage) requires two measurements separated by the minimum interval.

## Flight Recorder

`recorder.rs` stores events and retention settings in SQLite under the Tauri app-local data directory. The macOS system `sqlite3` executable is called directly with fixed arguments (no shell); SQL string literals are escaped and filter values and retention bounds are validated. A mutex serializes writes, SQLite transactions make insert/prune and settings/prune atomic, and a busy timeout handles contention. Event queries return at most 200 rows. Events are retained for both a configured age and maximum count; updates prune immediately after UI confirmation. No database migration beyond schema version 1 has yet been needed.

Application startup and navigation, route-interface changes during sampling, and one real telemetry snapshot per minute are recorded while the app is running. The recorder does not collect other applications' activity or operate when AEGIS is closed. Confirmed native command outcomes are saved as automation events, including duration and a bounded output or error excerpt. Timeline search is literal case-insensitive substring matching. SQLite spawns occur for events and queries, so this is not a persistent in-process writer; query and cleanup performance at large retention limits should be profiled.

## Bounded native command runner

The reviewed runner maps each variant to an absolute system executable and immutable arguments. It rejects invalid limits and arguments, checks executable location, file type and permissions, clears the environment, closes stdin, captures bounded output, times out and reaps the direct child. The execution endpoint accepts only exact allowlisted IDs, applies fixed defaults, and serializes execution. The frontend confirms the specific executable and arguments; the IPC endpoint itself relies on the trusted local WebView for that confirmation and should not be treated as a security boundary against a compromised WebView. Flight Recorder stores an output excerpt and explicit failure or success, and the UI reports if persistence fails.

The runner assumes the system executable directories are protected by macOS SIP; it does not verify SIP state. Timeouts kill the direct child, not an entire descendant process group. Allowlisted commands are fixed macOS read-only tools and do not accept user arguments; do not extend the set to tools that spawn untrusted descendants without process-group supervision. Legacy telemetry and SQLite subprocesses are not migrated to this runner in this milestone.

## Experimental cross-user boundary

The standalone battery IPC experiment uses kernel-reported Unix socket peer user IDs at both ends and exposes only a read-only battery percentage. It does not identify a specific application within a user account and must not be used to authorize desktop actions. It is not installed or integrated with AEGIS; see `native/cross-user/README.md` for limitations and test instructions.

The separate hardening experiments resolve a socket peer through a kernel audit token, validate a pinned code hash, and test synthetic message policy. They are not connected to the battery IPC or any action path. Replay state is not durable and local Ollama service identity is unauthenticated. See `native/cross-user/HARDENING.md`.

An independent SQLite ledger experiment tests durable duplicate-nonce rejection and atomic admission/audit insertion, but it is not used by the IPC or authorization path and lacks production database hardening and retention. The isolated fixture ends on native verification without a second model decision; it is not a remote controller.

The offline developer console's `AEGIS ASK CRIMSON` path and its deterministic natural-language path use the reusable typed lookup in `native/crimson-hour`. The same authorized, replay-protected route admits recognized Crimson messages, resolves relative dates with an injected America/Chicago clock, and keeps bounded conversation context for follow-ups. It evaluates fictional dashboard fixtures through the verified pure `sessions.mjs` and `dashboard.mjs` modules, runs the fixed local Node bridge with bounded JSON over stdin/stdout and no shell, and returns a one-line simulated reply within the existing 96-byte cap. Enrollment wording returns a simulated preview only and never enrolls or falls through to another provider. `readDashboard` remains reserved for a future supervised browser check. It does not read the live portal, write enrollment, access Messages, call a model or send anything externally.

The standalone `native/imessage-ping` experiment is not registered with the Command Center or connected to computer-use IPC. Its manually started long-running fixed-response listener, user-entered sender allowlist, read-only private Messages-store query, and separate replay ledger are documented in its README. It is not a supported Messages API or an authorization boundary for desktop actions.

The [deployed native fixed-ping app](native/messaging-native/README.md) is a separate UID 502 AppKit process. Its preflight prepares the listener's read-only SQLite query and uses fixed no-send Apple Events before normal listener startup. The native app and Python fallback share the listener lock and replay ledger. The signed app passes the validated recipient only through an anonymous stdin pipe to the fixed reply helper. The exact installed app opens at UID 502 login and its listener was verified across Fast User Switching. The deployed app handles fixed pings only.

The [disposable GPT-OSS qualification harness](native/messaging-native/synthetic-ai/qualification/README.md) reuses the signed synthetic messaging IPC boundary. A single synthetic batch can reach the pinned UID 501 runner only after reciprocal audit-token authentication and launchd process-group validation. The runner is staged outside Ollama's update path with a private working directory and an allowlisted environment. The client keeps its temporary replay ledger and fake PING sender separate from Fixed Ping. Qualification uses the installed model and private Unix sockets and returns only timing, resource, and cleanup evidence.

The [conversation pilot](native/messaging-native/synthetic-ai/qualification/PHASE_2_5.md) keeps one bounded in-memory context on the messaging side. The inference server receives typed, request-scoped history over reciprocally pinned IPC. Only a correlated result with confirmed model cleanup and an on-time successful submission can update context. The deployed Fixed Ping executable uses its existing fixed-ping route.

The Phase 2.5 backend tracks the current operation per connection. The private qualification log contains fixed result categories and monotonic integer phase durations. When inference and teardown both fail, the refusal retains the original step and reason and adds the cleanup category. Diagnostic state keeps allowlisted labels and durations. The signed pilot discards process IDs, paths and raw errors in its diagnostic callbacks. Recovery-required errors still retire the backend. The staged diagnostic pair retains reciprocal pins and the kernel memory-pressure gate. Before each model launch, the gate accepts only a successful full-width reading of normal (1) or warning (2). Critical pressure (4), mixed or unknown values and query failures prevent admission. Its 96-token generation limit and 96-byte UTF-8 reply limit are independent. The signed mock regression injects pressure levels only in its fixture build and exercises tokenizer, completion, byte-limit refusal and confirmed cleanup without a real model.

## Experimental local inference qualification

`native/messaging-native/synthetic-ai/qualification/LocalInference.swift` adds an isolated local inference adapter for Phase 3.0. It is disabled by default and is not connected to the command center, the messaging route, the developer console providers or the Crimson lookup bridge. Qualification code calls it only with synthetic fixtures and sends requests only to the fixed numeric loopback endpoint `http://127.0.0.1:10100/inference/v1/chat/completions` for the installed 4B model. The adapter enforces strict JSON Schema structured output, bounded request and response sizes, timeouts, cancellation, redirect rejection and no proxy, cookie or cache use. Model output is untrusted: strict schema and deterministic checks validate it, and failures use deterministic fallback. Model-only execution is not enabled. The hybrid qualification path keeps the deterministic Crimson path authoritative and consults the model only for admitted gaps. The Magnitude listener is unauthenticated loopback TCP, which is reachable by other local accounts; it is not an account isolation boundary. See `native/messaging-native/synthetic-ai/qualification/PHASE_3_0.md` for Phase 3.0 results. Phase 3.1–3.5 add the still-disabled `CrimsonHybridPipeline.swift`, deterministic Crimson reliability fixes, adversarial regressions, the 243-case extended synthetic qualification harness, and the security and production-readiness assessments in `PHASE_3_3_SECURITY_REVIEW.md` and `PHASE_3_5_PRODUCTION_READINESS.md`. The live read-only Crimson provider remains a design only and is not activated.

## Crimson snapshot candidate (offline, not deployed)

Phase 4.0B compiles the read-only Crimson snapshot provider into the Phase 2.5 candidate bundle. The signed ad hoc staging bundle contains the five pinned JavaScript modules under `Contents/Resources/crimson-hour` and resolves them from its own bundle, never from the repository. The candidate route (`PilotCrimson`) is default off behind `AEGIS_CRIMSON_SNAPSHOT=1`, rechecks a kill-switch file for each message, admits natural-language Crimson text only through the deterministic gate, refuses non-Crimson ASK messages without inference, and uses truthful `CRIMSON snapshot` wording within 96 bytes. Sender authorization, replay, single-flight, deadline and uncertain-delivery checks stay in the existing route. The proposed exchange file is `/Users/Shared/AEGIS Crimson Snapshot/snapshot.json`, owned by UID 501, mode `0600`, with a mode `0700` directory and a single UID 502 search/read ACL pair. The candidate is not deployed to UID 502, and no live portal or Messages exchange has been verified. Phase 4.0C documents the exact capture template, copies the signed candidate into a UID 502-owned location, and gives a supervised runbook and rollback procedure without deploying or registering it. See `native/messaging-native/synthetic-ai/qualification/PHASE_4_0B.md` and `native/messaging-native/synthetic-ai/qualification/PHASE_4_0C.md`.

## Phase 5 service architecture (offline, not deployed)

Phase 5 adds shared service abstractions in `native/messaging-native/synthetic-ai/qualification/ServiceCore.swift`: capability descriptors with independent enable flags and kill switches, default-off runtime configuration, service health, fixed-label structured logging, an `AssistantProvider` interface and router, and a reply transport adapter. `PilotCrimson` is one provider behind this core; the existing iMessage authorization, replay, single-flight, deadline and uncertain-delivery route stays unchanged. `stage.sh` accepts `AEGIS_SIGN_IDENTITY`, the required `AEGIS_SIGN_FINGERPRINT` exact SHA-1 pin, and `AEGIS_APP_IDENTIFIER` for a stable local signing identity and fixed bundle identifier; ad hoc signing remains the default. The qualified permanent identifier is `com.aegis.conversation.service`, with designated requirement `identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"`; exact executable CDHash pins for IPC and runner integrity are unchanged. Stable signing qualification and the supervised installation procedure are in `native/messaging-native/synthetic-ai/qualification/STABLE_SIGNING.md`. The snapshot contract now records observation times for unauthenticated and unavailable states, expires dated and legacy undated states, and adds pure refresh scheduling, capped failure backoff and last-known-good status. `native/crimson-hour/provider.mjs` is an offline read-only observation boundary that rejects credential-shaped fields and stale observations; it performs no network or browser access. See `native/messaging-native/synthetic-ai/qualification/PHASE_5.md`.

Phase 5.2 adds persistent service engineering in `native/messaging-native/synthetic-ai/qualification/ServiceLifecycle.swift`, `ServiceManagement.swift` and `ServiceAgent.swift`, plus `service-launch-agent.sh` and `native/crimson-hour/scheduler.mjs`. The prepared (uninstalled) UID 502 LaunchAgent runs the permanent app with `--service`: fixed account/path checks, stable requirement verification, an empty build-approved capability allowlist so flags cannot enable Crimson, exclusive listener lock, bounded crash recovery (5 launches per 10 minutes, 1s to 30s backoff), atomic 0600 health reporting with staleness detection, graceful SIGTERM/SIGINT shutdown, and a read-only management socket that requires UID 501 plus an exact CDHash pin (empty/default deny-all). The refresh scheduler is pure offline code built on the existing snapshot lifecycle policy and mock provider data; no timer, live provider or listener is active. No LaunchAgent was installed or loaded, the installed app was not modified, and the Crimson kill switch remains active. See `native/messaging-native/synthetic-ai/qualification/PHASE_5_2.md`.

Phase 5.3 fixes stopped health reporting so `listenerLock` reflects actual ownership after release, drains the heartbeat before shutdown, and removes only the bound socket identity. The management socket moves to `/private/tmp/com.aegis.conversation.502/management.sock` in an owner-only 0700 UID 502 directory with one proposed extended ACL: UID 501 search on the directory and write on the socket only. Private health and recovery files stay in the UID 502 support directory. The service reads a signed external client-pin manifest at `/Users/AEGISaegis/Library/AEGIS Conversation Service/approved-clients.json` for each connection. An Ed25519 key compiled into the service through `AEGIS_CLIENT_PIN_PUBLIC_KEY` authenticates it. A missing, invalid, or tampered manifest falls back to an empty deny-all list with `pin_configuration_invalid`. A lower generation is refused while running with `pin_generation_rollback` and accepted after a supervised restart. The ACL helper uses `lstat` and `acl_set_link_np`, requires owner-only socket mode `0600`, and the socket boundary removes only a stale UID 502 socket. This breaks the reciprocal pin cycle: only the Command Center pins the service CDHash at build time. A Rust Tauri command `conversation_service_status` validates the local UID, socket boundary, kernel peer UID, and an exact service CDHash requirement (build-time `AEGIS_SERVICE_CDHASH_PIN`, fail-closed when absent), then reads only `status` and `capabilities` over separate bounded connections. Responses are strict version 1 contracts; malformed, stale, offline, unauthorized, incompatible, timeout, disconnected, and failed-recovery states are explicit, and stale data is never marked operational. The new Conversation Service UI module shows live state, diagnostics, freshness, recovery, and capabilities with locked read-only controls. Real ACL application and signed manifest installation are deferred to supervised approval. The deployment-readiness review verified manifest rotation, tampering rejection, rollback, and independent signing offline, and inspected every synthetic UI state with review artifacts that were not installed. No live UID 501 to UID 502 connection was verified. Operator-provided deployment evidence for CDHash `aea1ca114e5f14755b098d394a7a6da4d0375718` is recorded in `native/messaging-native/synthetic-ai/qualification/PHASE_5_3.md`; it was not executed by the repository. A later supervised attempt with service CDHash `5eb15347fc6e7b1ca1b5cc804e6a8de6db97a48f` and Command Center CDHash `52b93ac4e6efaac78b9fc21bd82ead2bade3db14` failed dynamic peer verification with repeated `unauthorized_peer` denials and stopped in `crash_loop_stopped` after five recovery launches. The December 18 follow-up adds typed verification stages and OSStatus diagnostics, `failureSide` distinction in the UI, socket write/read hardening with bounded concurrent handling, bounded preflight-only lifetime, and corrected read-only app-bundle access and recovery procedures in section 8 of `PHASE_5_3.md`. Local signed-process tests confirmed that an unreadable peer fails at `guest_lookup` with OSStatus `100013`. The earlier termination cause is not established. The operator reports a successful December 18 supervised cross-account run after the read-access correction: authentication held, connectivity stayed up, graceful shutdown cleared the recovery ledger, the UI showed the offline state, and it reconnected automatically after restart. The repository did not execute that live run. Phase 5.4A adds a separate UID 501 refresh engine with an injected capture callback and an offline-only CLI. Phase 5.4B adds the uninstalled Chrome extension, native messaging host and gated UID 502 status reader described in `PHASE_5_4.md`. The status response adds optional paired refresh timestamps for the updated client. No installed service or browser configuration was changed. No LaunchAgent was installed or loaded and the Crimson kill switch remains active.

## Standalone voice core module (offline, not integrated)

`native/voice-core` is a separate Swift module for the future voice assistant. `VoiceAssistant` coordinates partial and final transcript text supplied by an external audio adapter; it does not open a microphone or use Tauri IPC. Wake phrase detection ("Hey AEGIS") gates idle input, rule-based intents return a confidence score with a 0.7 threshold, low-confidence input gets clarification, and follow-ups resolve from the last intent. History is bounded in memory. Modes are `idle` (low power), `listening`, and `speaking`; idle ignores speech without the wake phrase and timeouts do not run while speaking. `SystemSpeechOutput` uses the installed `/usr/bin/say` with text over stdin, no shell, and terminates the process for immediate interruption. `stop()` and stop/cancel phrases halt speech, discard pending input, and enter idle without spoken confirmation. The module is not compiled into AEGIS or any installed service; no model, network, or paid API is used.

## Account status preview

The separate AppKit tool samples UID 502's NSWorkspace every five seconds for the
Freebuff, Fixed Ping and Conversation Pilot bundle IDs. It atomically replaces a
one-byte snapshot in /private/tmp/com.aegis.status.502. A locked host-owned 0700
directory grants UID 501 search via ACL. The viewer checks directory and file
ownership, type, mode, frame and freshness. No paths, identifiers, messages or
commands are exchanged. Any process in the publisher account could fake presence.
Never authorize operations based on this signal. Time moves with the system clock.
Tests use a temporary same-user fixture. Two-session verification is separate.

## Phase 2.7 native management bridge

The Phase 2.7 bridge is a separate signed AppKit/SwiftUI app under
`native/management-bridge`. One bundle has two roles selected by the logged-in
kernel account: UID 502 (`AEGISaegis`) is the agent and UID 501 (`exampleuser`)
is the manager. Other accounts are refused. Both roles compute the expected peer
pin from their own kernel-backed code-signing CDHash with `SecCodeCopySelf` and
`SecCodeCopySigningInformation`. No writable pin file exists.

The transport uses a private Unix-domain socket at
`/private/tmp/com.aegis.bridge.502/bridge.sock`. The directory is owned by UID 502
mode `0700` with one ACL entry for UID 501 search only. The socket is mode `0600`
with one ACL entry for UID 501 write only. The server validates and removes only
its own stale socket. Both endpoints check kernel peer UID with `getpeereid` and
the peer audit token with `SecCodeCheckValidity` against the exact CDHash. The
peer account name is checked against fixed policy. Authentication failures close
the connection. Presence is never part of authentication or authorization.

The bridge protocol is one authenticated connection per bounded request. It
uses strict line envelopes, a UUID, 64-hex nonce, millisecond timestamp,
allowlisted operation, and validated argument. Frames are capped at 2048 bytes.
Responses carry a fixed category and allowlisted fields only, with no paths or
raw errors. Requests are fresh for 30 seconds with 5 seconds of future skew;
overflow timestamps fail closed. The agent commits nonce digest and unique
request ID to a private single-owner SQLite replay ledger under the dedicated
user-owned state directory `~/Library/AEGIS Management Bridge` before
execution. The state directory requires owner UID 502 and mode `0700`; the lock
and ledger require owner UID 502, mode `0600`, and one hard link. The ledger
rejects duplicates across agent restarts, caps at 10,000 rows, retains for 60
seconds, rejects unsafe permissions or sidecars, and fails closed when
unavailable. Local startup failures report the actual failing check, path, and
POSIX or SQLite cause in the agent window; protocol responses remain fixed
categories and allowlisted fields. Client request, server read, and response
write deadlines are 2 seconds, with four agent workers and no automatic client
retry.

Six approved diagnostic operations cover identity, self-test, signatures,
listener inspection, readiness, and sanitized summary. Presence indicators are
shown but never grant authority. Fixed Ping listener inspection is a shared-lock
probe only; Conversation Pilot stays explicitly unavailable. Typed start, stop,
and restart operations target only Fixed Ping and Conversation Pilot. The live
controller always returns `approval_required`; the in-memory mock controller is
used only for tests. Live buttons stay disabled. Login startup exists only as a
linted LaunchAgent plan and is not registered or loaded.

The manager UI uses a dark AEGIS-style AppKit/SwiftUI window with overview,
diagnostics, services, activity, connection and heartbeat indicators, readiness
checks, failure explanations, and disabled live controls. The agent UI shows its
kernel identity, self-pinned CDHash, counters, replay ledger, and locked policy
state. Static preview rendering is labelled design preview.

Build tests passed under UID 501 with same-account fixtures and mock services.
Actual UID 501 -> UID 502 operation is not yet verified; it needs the single
manual AEGISaegis session described in `native/management-bridge/PHASE_2_7.md`.

## Standalone AEGIS Voice preview

The Swift app in native/schoology/voice uses opt-in AVAudioEngine input and
SpeechAnalyzer progressive English transcription. Final segments accumulate
in memory. Volatile text replaces the pending segment. A HistorySession can
request a single fixed Schoology materials URL per session via NSWorkspace
using Chrome or the default browser. Recognition corrections cannot undo a
browser open. Spoken source labels produce transcript notes, not citations.
Selected help phrases debounce for 1.2 seconds before requesting a streaming
Apple on-device Foundation Models draft. No model output executes commands.
Page context is off by default. Opting in prefers the existing AEGIS
Schoology Chrome extension bridge. The extension keeps a persistent native
messaging port to `com.aegis.schoology`; `chrome-host.mjs` listens on a private
Unix socket at `~/Library/Application Support/AEGIS/Schoology/bridge.sock` in an
owner-only `0700` directory with a `0600` socket. The Swift app sends only
typed `readPage` or `openCourse` requests, and the host validates the structured
page with `page.mjs` before returning it. The extension waits for an existing
World History tab to finish loading and extracts bounded assignments,
deadlines, course folders, weekly agenda entries, source links, and visible
text from the allowed course root, materials, assignments, and agenda paths.
Navigation activates an existing World History tab or reuses another existing
Schoology tab. The extension makes no network requests and does not submit
forms or retrieve files. If the bridge is missing or unavailable, the app falls
back to a read-only Accessibility reader. That reader asks Chrome for its
accessibility tree, scans all non-minimized Chrome windows, decodes `AXURL` as
a CFURL or string, accepts only the configured World History course paths, and
waits briefly for loading. It collects at most 2,400 characters of static text
intersecting the web area, skips nested web areas and common form controls,
rechecks the window, URL, and viewport, and discards failed reads. Geometry does
not account for overlays. When page access is on and both paths fail, Voice
shows the error and does not call the model, so it does not fabricate an
answer. No screenshots or page files. The app does not select Chrome profiles
or persist audio or transcripts. No external model path, server, login item,
or Tauri IPC.
