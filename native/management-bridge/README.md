# AEGIS Phase 2.7 native management bridge

The Phase 2.7 bridge is one ad hoc signed native AppKit/SwiftUI app with two roles.
It selects a role from the logged-in operating-system account:

| Account | Role | Window |
| --- | --- | --- |
| `exampleuser` (UID 501) | Manager | Connection, diagnostics, services, activity |
| `AEGISaegis` (UID 502) | Agent | Local agent identity, listener state, policy |

Other accounts are refused. Both roles derive the expected peer pin from their
own kernel-backed code-signing CDHash. No writable pin file exists.

The bridge uses a local Unix-domain socket only. It has no TCP listener, no
shell, no Terminal, no arbitrary path input, and no credentials in files.

## Current staged app

Stage directory: `/Users/Shared/AEGIS-management-bridge.QfgASHhq`
App: `/Users/Shared/AEGIS-management-bridge.QfgASHhq/AEGIS Management Bridge.app`
Instructions: `/Users/Shared/AEGIS-management-bridge.QfgASHhq/START-HERE.txt`

Signing identifier: `com.aegis.management-bridge`
CDHash: `b8aaf55384a594658415a93c2af093237b072658`
Signature: ad hoc, local build. It is not notarized.

This corrective build uses the dedicated state directory
`~/Library/AEGIS Management Bridge` instead of `Application Support`.
The earlier stage `/Users/Shared/AEGIS-management-bridge.IsynULaL` is superseded.

The stage directory is owned by UID 501, group `staff`, mode `0750`. UID 502 is
in group `staff`. The app files are group-readable and group-executable only.
The stage holds no secrets.

Build, tests, offscreen UI previews, and the UID 501 manager UI smoke run passed.
Actual UID 501 -> UID 502 cross-account verification needs the single manual
AEGISaegis session in [PHASE_2_7.md](PHASE_2_7.md).

## Shortest manual setup: one UID 502 session

1. In the `AEGISaegis` (UID 502) session, double-click
   `/Users/Shared/AEGIS-management-bridge.QfgASHhq/AEGIS Management Bridge.app`.
2. Check that the window says `Bridge Agent · UID 502` and `LISTENING`.
   The agent creates `~/Library/AEGIS Management Bridge` with owner UID 502
   and mode `0700`. If startup is refused, the window names the actual cause
   and path. Closing the window keeps the agent running. Use Quit to stop it.
3. Return to `exampleuser` (UID 501). Double-click the same staged app.
4. Check that the manager window shows `CONNECTED`, a fresh heartbeat, and
   `AEGISaegis (UID 502)` in Account identity.

No Terminal command is needed for this setup. No login startup is registered.

Optional command-line checks from this worktree:

```sh
bash native/management-bridge/build.sh --preview
bash native/management-bridge/stage.sh
```

`build.sh` compiles the C ACL helper, signs two test binaries with different
identifiers, runs the bridge tests, builds and signs the app bundle, lints both
property lists, and optionally renders preview images. `stage.sh` copies the
signed app to a new random folder in `/Users/Shared` with group `staff` access.

App options:

- No role option: infer the role from UID 501 or UID 502.
- `--agent` or `--manager`: require the matching account, or refuse to start.
- `--ui-smoke`: open the real window, print a fixed smoke line, and exit.
- `--print-startup-plan`: print the prepared LaunchAgent XML. It writes nothing.
- `--render-preview <directory>`: write static design previews. Sample data is
  labelled as a preview and is not live.

## Implemented capabilities

### Live diagnostics

The manager polls a bounded heartbeat every 2.0 seconds. It marks the connection
stale after 6.0 seconds without success. The interface shows:

- Connection phase: connecting, connected, stale, or unavailable.
- Last successful communication and its age.
- Bridge uptime and agent account identity.
- Application presence for Freebuff, Fixed Ping, and Conversation Pilot. This is
  labelled presence-only and never authorizes an operation.
- Bridge listener health, Fixed Ping shared-lock probe state, and explicit
  unavailable state for Conversation Pilot.
- Diagnostic error category with a fixed explanation.
- Session activity memory of the last 80 events.

### Approved diagnostic operations

All requests are typed, authenticated, fresh, and replay-checked:

- `verify_identity`: checks local UID/name, self signature, and verified peer.
- `self_test`: six bounded checks for identity, signature, state directory,
  replay ledger, listener socket, and service plane.
- `verify_signatures`: checks this bridge build and, when installed, the Fixed
  Ping app identifier and recorded CDHash.
- `inspect_listeners`: checks the bridge socket state and the protected Fixed
  Ping lock file without changing it. It labels the probe as lock-only, not a
  Messages health claim.
- `check_readiness`: evaluates all six bridge checks and reports `ready` or
  `not_ready`.
- `diagnostic_summary`: returns allowlisted status with no paths or raw errors.

### Service management preparation

Typed `service_start`, `service_stop`, and `service_restart` operations accept
only `fixed-ping` or `conversation-pilot`.

- `MockServiceController` is in-memory only. It tests start, stop, restart,
  idempotence, unavailable services, injected failure, and recovery.
- `LockedServiceController` is the live controller. Every attempt returns
  `approval_required`, changes nothing, and starts or stops no process.
- The interface shows both approved services and disables live control buttons.
  Readiness passes the service plane as `locked`, not as live control.

Live service control activation needs separate explicit approval.

### Startup preparation

`LoginStartup` prepares a bounded Aqua-session LaunchAgent plan for
`com.aegis.management-bridge.agent` with `--agent`, `RunAtLoad=true`, and
`KeepAlive` only on a non-zero exit. It passes `plutil -lint`.

This build writes no plist and calls no registration API. Login startup stays
`prepared_not_registered` until separate explicit approval.

## Security model

- **Socket boundary:** `/private/tmp/com.aegis.bridge.502/bridge.sock`. The
  socket directory is mode `0700`, owned by UID 502, with one ACL entry granting
  UID 501 search only. The socket is mode `0600`, owner UID 502, with one ACL
  entry granting UID 501 write only. The server checks the existing directory and
  socket before use, refuses unsafe paths, and removes only its own stale socket.
  The client checks socket owner UID 502, socket type, and absence of world-write.
- **Mutual authentication:** both ends call `getpeereid` for the expected Unix
  UID and inspect the peer audit token with `SecCodeCheckValidity` against a
  `cdhash` requirement. The expected hash is the executable's own CDHash from
  `SecCodeCopySelf` and `SecCodeCopySigningInformation`. The account name for
  the peer UID must also match policy. Any failure closes the connection. A
  presence signal is never part of authentication or authorization.
- **Protocol:** one authenticated connection per request. Strict request and
  response envelope lines. Request contains a UUID, 64-hex nonce, millisecond
  timestamp, allowlisted operation, and a validated argument. Response contains
  the request ID, `PASS` or `FAIL`, a fixed category, and allowlisted key/value
  fields. Frames are capped at 2048 bytes. Fields are capped at 24 entries,
  31-byte lowercase keys, and 200 printable ASCII value characters with no `=`.
  No paths, prompts, credentials, or raw errors cross the protocol.
- **Freshness and replay:** requests are accepted only within 30 seconds and
  at most 5 seconds in the future. Overflowing timestamps fail closed. Before
  execution, the agent admits the request in a durable SQLite ledger by nonce
  digest and unique request ID. A duplicate returns `replay_refused` and does
  not execute again, including after agent restart. The dedicated state
  directory is `~/Library/AEGIS Management Bridge`, directly under the
  user-owned Library folder and separate from `Application Support`.
  It holds the state lock and replay ledger. It requires a private `0700` owned
  directory, a mode `0600` single-link database and lock, a held single-owner
  lock, no SQLite sidecars, safe PRAGMA settings, and a maximum of 10,000 rows.
  Retention is 60 seconds. Unsafe state fails closed. The old
  `~/Library/Application Support/AEGIS/Management Bridge` path is not used or
  migrated; the failed startup created no state there.
- **Deadlines and bounds:** client request deadline is 2 seconds; server frame
  read and response write deadlines are 2 seconds each; the agent allows four
  concurrent workers and refuses excess work as overloaded. The client makes no
  automatic retry, so a timed-out request cannot execute twice.
- **Startup error reporting:** local startup failures show the specific cause
  and path in the agent window and the `BRIDGE_AGENT_FAILED` line. Causes
  include directory creation with POSIX error and errno, wrong owner or mode,
  symlink, existing non-socket path, busy state lock, SQLite sidecar, invalid
  ledger, and socket bind or ACL failure. The protocol still sends only fixed
  categories and allowlisted fields, with no paths or raw errors.
- **No broad capability:** no shell, no Terminal, no process spawn in the app,
  no arbitrary path input, no network API, and no external listener. The only
  C helper sets one ACL entry on the owner-validated directory or socket path.
- **Vendored reviewed pieces:** `AuthenticatedTransport.swift` and
  `PeerIdentity.swift` come from reviewed commit
  `550369c1ef8a9eb9019cc413fe94cc0efaecc74e`, except the `PeerIdentity` header
  comment. Account policy, protocol, replay, services, and diagnostics are
  Phase 2.7 code.

## Tests and status labels

`bash native/management-bridge/build.sh` runs 221 checks and passed with 0
failures. Coverage includes:

- authentication failure with a differently signed probe process and wrong pin;
- wrong local policy UID and wrong peer UID rejection before execution;
- replay refusal for duplicate request ID, duplicate nonce, and restart;
- malformed frames, fields, timestamps, oversized frames, timeout, and recovery;
- stale heartbeat, disconnected endpoint, unavailable service, and recovery;
- six diagnostics, readiness, summary path hygiene, and locked live controls;
- multi-thread-free deterministic mock start, stop, restart, failure, and recovery;
- startup plan shape, plist lint, and no credentials;
- ACL modes, stale socket recovery, and unsafe path rejection;
- dedicated `~/Library/AEGIS Management Bridge` path, private state creation,
  and cause-specific startup errors for permission denied, wrong mode, symlink,
  busy lock, SQLite sidecar, agent startup, and unsafe socket path;
- manager navigation retention across snapshot updates and state resets;
- incomplete pre-request connections not counted as answered requests.

All these bridge tests are **simulated same-account fixtures**. They run as UID
501 on a temporary Unix socket and use mock services and mock presence. The
differently signed probe tests real code-signature rejection but still runs as
UID 501. They do not prove real UID 501 -> UID 502 operation.

The UID 501 manager UI smoke run launched the real signed window and printed
`UI_SMOKE_OK role=manager phase=unavailable` with the agent absent. The app
refused `--agent` under UID 501 and exited with the fixed failure line. The
actual UID 502 agent launch is the remaining manual session.

## Remaining limits

- Actual cross-account verification is pending the single UID 502 session with
  the corrected staged app. The previous build failed before creating any state
  because UID 502's `~/Library/Application Support` was root-owned.
- The build is ad hoc signed for this Mac. It is not notarized or deployed.
- Application presence can be faked by any process in that account. It stays
  informational and never authorizes anything.
- The Fixed Ping listener check proves only that the protected lock is held or
  free. It does not prove Messages access or reply readiness.
- Conversation Pilot has no verified live listener probe and stays unavailable.
- The Fixed Ping signature check reports a valid different build as
  `verified_other_build`; it does not replace the installed app.
- Live service controls are locked. The mock controller touches no process.
- Login startup is prepared only. No LaunchAgent is written or loaded.
- Manager activity is in memory only and is lost when the manager quits.
- `--render-preview` uses static sample data. It is not live telemetry.

## Approval gates

Separate explicit approval is required before:

- activating any live start, stop, or restart control;
- registering or enabling login startup;
- replacing or modifying an existing deployed listener or application;
- adding any external network interface;
- notarizing, deploying, or distributing a new build.
