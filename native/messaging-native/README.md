# AEGIS Fixed Ping deployment

This standalone AppKit app continues the fixed-ping listener from
`manual/messaging-native` at `7f533e245e84c1fc44171cfc2a943214c4448745`.
Development is isolated in `codex/native-fixed-ping` at
`/Users/exampleuser/Projects/AEGIS/aegis-native-fixed-ping`.

## Signed identity

- Installed app `/Applications/AEGIS Fixed Ping.app`
- Staged copy `/Users/Shared/AEGIS-fixed-ping-review.n8oZ4Y6x/AEGIS Fixed Ping.app`
- Bundle ID `com.aegis.messaging.fixed-ping-login.dev`
- CDHash `18ab3e0063c642b7a02989b93c4329cbe004cc9e`
- The arm64 app is ad hoc signed. Strict verification passed before and after staging.
- The staging directory holds only the app and is listable by UID 502. UID 501 owns the staged files. Group and other users have no write access.

## Verified deployment on December 10, 2026

The user verified the installed app's signature, bundle ID, and CDHash. The
repository audit independently rechecked the strict signature and matching
identity. Source build commit `45b57a6ebad5361fe462407824a79b001bc305d7`.

- In AEGISaegis (UID 502), the installed app passed the read-only Messages schema
  check, Messages Automation check, and eligible iMessage account check.
- The Python foreground listener exited cleanly and released the shared lock.
  The native app became the sole observed lock owner. One authorized
  `AEGIS PING` produced one `AEGIS ONLINE` reply.
- The app's listener startup preference and the exact installed app's
  **Open at Login** entry were verified at UID 502 login. The native listener
  continued through Fast User Switching to the personal account. PID 70802
  remained the sole observed listener across that switch. A later process
  metadata check still showed PID 70802 running as UID 502.
- The Python fallback, sender configuration, and shared replay ledger were
  preserved. The legacy Python LaunchAgent stays disabled.

Full reboot recovery was deferred. Sleep/wake and recovery from a crash remain
unverified. The app starts after the dedicated macOS user logs in. Fast User
Switching keeps that user logged in, and the listener runs independently of
Terminal and ChatGPT Desktop.

## Permissions and behavior

`--preflight-only` exposes only the no-send check. The normal start action and
the opt-in startup preference are unavailable in that launch. An unexpected
launch argument or a process outside the dedicated UID 502 account fails
closed. In either launch mode, the permission check opens Messages SQLite
read-only and only prepares the fixed listener statement against the schema.
It never binds a recipient, steps the statement, or opens configuration,
listener lock, or replay state. Then two fixed Apple Events test Automation
and whether exactly one enabled, connected iMessage account is available.
Only fixed categories reach the UI. A failing stage prevents subsequent
checks. Normal listener startup requires all three checks to pass.

The listener keeps the existing private configuration format, shared
single-listener lock, SQLite replay ledger, and exact authorized ping policy.
The fixed reply keeps the same iMessage eligibility and matching participant
checks. It supplies the script and validated recipient through stdin to
`/usr/bin/osascript -`. The process arguments and fixed environment contain
no recipient. Reply stdout and stderr are discarded. The helper has one
15-second monotonic deadline for stdin and execution, with up to two seconds
for cleanup. The runner uses the direct-child ownership and reaping logic
from the separately tested AI IPC branch (`550369c`). Early closure or
failure after any script input is conservatively treated as unknown delivery.
There is no automatic reply retry. Normal Quit waits for the worker before
releasing the listener lock. Closing the normal app's window leaves it running.

The app has no login-item registration code. Its checkbox controls listener
startup when macOS opens the app. After opt-in, the permission checks run
before the listener opens. If Messages is not ready at login, the app reports
the failure and awaits manual action. An app that exits during the dedicated
GUI login session requires a manual relaunch.

## Build-time validation on December 10, 2026

- `native/messaging-native/build.sh` passed six synthetic suites. The focused
  suite covered script compilation without execution against Messages, empty
  script argv with stdin input, adversarial recipient rejection, fixed probe
  categories, deadlines, early closure, and the preflight-mode gates.
- The other suites passed 20 policy, 9 SQLite reader, 7 replay ledger, 8
  protected-state, and 10 listener checks. The SQLite fixture confirmed missing
  columns fail schema validation and the database bytes were unchanged.
- `npm run build` passed with the Vite chunk-size warning. The offline
  `cargo test --locked --manifest-path src-tauri/Cargo.toml` passed 19 tests.
- The signed native app reached its preflight UI under UID 501 and reported
  `WRONG_ACCOUNT`. The smoke-test process exited. UID 502 deployment and
  live reply verification took place subsequently, as recorded above.

## UID 502 recheck and recovery

To recheck permissions in the installed app, run this in a new Terminal
window under AEGISaegis. The running listener can retain its lock while the
preflight-only instance checks permissions.

```sh
/usr/bin/open -n -a "/Applications/AEGIS Fixed Ping.app" --args --preflight-only
```

Choose **Check Messages permissions without sending** and require all three
stages to say `PASS`. Quit the preflight instance. For a failed login launch
with the normal app present, open Messages in UID 502, wait for it to connect,
repeat the checks in the normal app, and start the listener after all pass.
If the app has exited, verify that the shared lock is free before reopening
the exact installed app in normal mode.

Check listener ownership as UID 502:

```sh
/usr/sbin/lsof -nP -a -u 502 "/Users/AEGISaegis/Library/AEGIS Ping Bridge/listener.lock"
```

A running deployment has one native lock owner. For a rollback to Python,
remove the exact native **Open at Login** entry, turn off its startup
checkbox, and quit the normal app with Command–Q. Once the lock check shows
no rows or warnings, use the existing verified fallback in UID 502:

```sh
/bin/sh "/Users/AEGISaegis/Library/AEGIS Ping Runtime/launch-verified.sh"
```

Expect **AEGIS runtime integrity verified.** and the Python listener's
**Ready** line. Keep the sender configuration, lock file, and replay
database in place, and keep the Python LaunchAgent disabled.
