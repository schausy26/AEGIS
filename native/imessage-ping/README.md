# Isolated iMessage ping experiment

This is an experimental manually started listener, not a supported AEGIS feature or desktop-control interface. It runs only in the dedicated `AEGISaegis` macOS account. It has no AI, IPC, browser, GUI-control, shell-command or LaunchAgent capability. The sender is entered interactively each run, not stored in source or shell history. Each accepted exact `AEGIS PING` may receive the fixed `AEGIS ONLINE` reply. The listener runs until stopped with Control-C, an unrecoverable error, or account/session termination. A restart takes a new baseline and discards messages already present, including those arriving while stopped.

## Interfaces and privacy

The macOS Messages scripting dictionary at `/System/Applications/Messages.app/Contents/Resources/Messages.sdef` provides a `send` command to a participant; it does not expose an ordinary incoming-message stream. A public Messages extension callback covers messages sent through its own extension while active, not general chat traffic. This experiment instead opens the dedicated account's `~/Library/Messages/chat.db` read-only with SQLite, takes the maximum message row ID as its startup boundary, and polls only newer incoming `iMessage` rows for the exact typed sender handle. It requires a single associated chat and a single matching participant and exact plain text. Missing columns, ambiguous identities, groups, reactions/attachments without exact text and database errors fail closed. Apple's private schema and rich-text representation can change; this is an unsupported integration, not an Apple API contract. The startup maximum queries row identifiers only; older message bodies are never requested. The private store may contain sensitive information beyond what the query returns.

Sender identity is taken from Messages database metadata and matched to the chat participant, never inferred from message text. This is not independent cryptographic proof of a sender: local database tampering, account compromise, and carrier/Apple-account routing remain outside this prototype's assurances. Do not use it to authorize computer actions. No message bodies, sender addresses, conversations, or model output are logged. SQLite state at `~/Library/AEGIS Ping Bridge/replay.sqlite3` stores only SHA-256 digests of admitted message GUIDs, not the message text or sender. Admissions commit before the send attempt. The persistent ledger never deletes its records and stops admitting at 100,000 IDs; it never retries an ambiguous send, which can cause a missed reply if a send fails or the process stops after admission. A separate lock prevents multiple listeners. In-memory duplicate tracking is bounded; the persistent ledger remains authoritative. Responses are spaced by at least five seconds. A same-account attacker can still interfere with the process or its files; this is not a secure IPC endpoint.

The fixed AppleScript checks for exactly one connected iMessage account, looks up the approved participant by the account-qualified participant ID, and verifies the returned handle before sending the fixed text. Its return means the request was accepted by the Messages scripting interface, **not** that the message was delivered. The script is compiled during development, but successful compilation does not prove delivery works.

## Permissions and live test (explicit user approval required)

Reading the dedicated account's Messages database is protected and will likely require Full Disk Access for the actual responsible Terminal or Python executable that macOS identifies. Full Disk Access is broad, not restricted to Messages. Sending with AppleScript requires macOS Automation permission for the responsible process to control Messages. The exact process to grant can depend on how it is launched; check System Settings and TCC attribution rather than assume. These permissions apply in the AEGIS account and must be approved before granting; do not reset TCC, modify the personal account's permissions, or grant unnecessary Accessibility/Screen Recording permissions. The listener also creates the replay ledger in the dedicated account's Library directory as described above.

### Startup diagnostics

After the initial live test exited before `Ready`, its generic error did not reveal whether the replay ledger, database open, or startup-boundary query failed. Run the following **diagnostics-only** command as the dedicated account to distinguish them:

```sh
/usr/bin/python3 /Users/Shared/aegis-ping/p --diagnose
```

That temporary shortcut points to this worktree's `bridge.py`. The diagnostic inspects the existing replay ledger without creating it or changing its permissions or contents. If its ownership, type, permissions, or link checks fail, it reports the specific condition and stops before opening Messages. If the ledger passes, it opens the Messages database read-only, checks fixed schema metadata and the query plan, and checks the highest row ID. It does not fetch message bodies, listen, send a reply, or print raw exceptions, sender addresses, database paths, or message content. It exits after reporting its stage. A missing ledger is reported; the ordinary listener can create one during its explicitly approved startup. SQLite may report only a generic failure on the macOS system Python; the diagnostic does not assume that such an error proves a privacy-permission denial. Share the complete sanitized stage message before changing permissions. If a privacy denial is actually confirmed, identify the responsible app and obtain the user's approval before changing its access.

The original location under `~/Library/Application Support` failed its owner check: the user reported that directory was root-owned and mode 0755. The user approved using `~/Library/AEGIS Ping Bridge` instead. The earlier bridge stopped before creating a ledger or admitting a message. No prior state is automatically migrated: if any older version or separate instance has an admitted-message ledger at the old location, stop and review replay preservation before using this new location.

To create the specifically approved new ledger and run only the startup checks, use `--initialize-diagnose` instead of `--diagnose`. It creates only the bridge's private ledger folder and file if absent; it never changes permissions on existing paths, fetches message bodies, listens, or sends. This option must only be used after the user approves the exact ledger location.

### Reply-path diagnostics

The first authorized ping reached reply submission, but the 15-second `osascript` timeout expired. The message was admitted to the replay ledger before submission, and its delivery remains unknown; the bridge will not retry it. The macOS log shows an AppleScript process requesting Messages scripting information, but does not establish the reason for the timeout.

`/usr/bin/python3 /Users/Shared/aegis-ping/p --diagnose-reply` performs three fixed, separately bounded checks: the AppleScript runtime, preparation of a Messages scripting reference, and a count-of-accounts Apple event. It does not open the Messages database or ledger, fetch messages, retrieve account names or send a reply. The account count and all raw script output/errors are discarded. macOS may display an Automation permission prompt when Messages is referenced; identify the responsible application and get the user's approval before accepting any new access. A successful account-count request does not establish that a message can be sent. A timeout or failure alone does not prove whether authorization or Messages is responsible.

The first live `--diagnose-reply` run reported that all three checks passed. This does not prove those steps were responsive during the earlier timeout. A separate `--diagnose-target` mode asks for the approved sender interactively and compares two participant lookups without sending. In the AEGIS account, the filtered participant query produced scripting error -10000; the exact participant-ID reference passed and its handle matched. The fixed reply now uses that verified ID lookup. Each diagnostic step has a 15-second limit; it does not open the Messages database or replay ledger. The script returns fixed categorical statuses or a validated numeric error code, and the bridge never displays raw output or error text. The sender is passed as an argument to a short-lived local `osascript` process and may be visible to other processes with appropriate privileges. Errors or timeouts do not prove a specific cause, and passing a lookup does not prove that a subsequent send will complete or be delivered. Do not retry the earlier admitted message.

1. With the user's explicit approval, sign into the AEGIS macOS account, open Terminal and run the command below. Enter the approved normalized E.164 sender only at its prompt. Do not use `sudo`.
2. Start the listener before sending a test message; wait for its `Ready` line. If macOS requests permissions, stop and confirm the exact responsible app before granting them. Do not inspect the database or history manually.
3. From the specifically authorized sender, send exactly `AEGIS PING`. Check that the iPhone receives `AEGIS ONLINE`; local send acceptance is insufficient proof. Additional pings are processed by the same listener, with at least five seconds between reply attempts.
4. To test Fast User Switching, leave the listener running, return to the personal desktop and repeat with new pings. Record the phone result and the listener outcome separately. Stop manually with Control-C in the AEGIS Terminal; do not use a PID-based kill command.

```sh
/usr/bin/python3 /Users/exampleuser/Projects/AEGIS/aegis-imessage-ping/native/imessage-ping/bridge.py
```

On November 24, 2026, the user reported one successful foreground round trip after the participant-ID change: Terminal reported that the fixed reply was submitted, and the user confirmed that `AEGIS ONLINE` arrived on the iPhone. The user then reported a second successful reply after starting a fresh listener and switching to the personal desktop, and confirmed the personal desktop was active when it arrived. The second run's Terminal output was not independently inspected; its result is based on the user's report. These two samples do not establish ongoing reliability. The earlier timed-out message remains admitted and was not retried.

This path assumes its parent directories are traversable by the standard AEGIS account. No service or autostart is installed. A separate launch mechanism and service installation require explicit authorization and security review. The private schema worked for the earlier one-shot tests but remains undocumented and may change.

### Lifecycle, recovery, and limits

- While the account stays logged in, Fast User Switching leaves its user processes running in principle, but the previous observation was for the earlier one-shot version. This long-running listener requires a new live test.
- Closing Terminal, logging out of the AEGIS account, restarting the Mac, or stopping the listener ends this manually started process. It will not automatically resume. Messages received while stopped are not processed at its next start.
- During sleep the listener cannot poll; after wake it may resume or encounter a database error. This has not been tested on the live listener. Messages received and committed while it remains running are considered on the next successful poll; delayed or partial private-store updates can still be missed.
- If database access temporarily fails during polling, the listener retries at most five times with 1, 2, 4, 8, and 16 second waits. It reopens only the same device/inode and preserves its in-memory cursor. A changed database identity, row-ID regression, schema incompatibility, or exhausted retries stops the listener rather than silently rebaselining. An in-place rewrite that preserves the inode and increasing row IDs cannot always be detected.
- A disconnected Messages service may cause reply submission to fail or time out. The admitted ID is retained and never retried, since delivery may be uncertain. The listener does not claim to monitor connection state; a later new ping can be attempted after connectivity returns.
- Duplicate suppression is keyed by the Messages GUID and depends on the intact local ledger. A reimported or edited logical message with a new GUID, same-account tampering, identity spoofing, or a database rewrite cannot be treated as cryptographically identical. SQLite commits and a single-instance advisory lock provide at-most-once submission per recorded GUID, not exactly-once delivery.
- A LaunchAgent could run under the logged-in AEGIS user rather than root, but this prototype requires interactive sender entry and has no approved secure noninteractive configuration or stable app identity. No agent plist is installed, enabled, or shipped as an active service. Test account-specific Apple Events and database permissions, failure throttling, stop behavior, and logout/login behavior before considering a user-approved installation. See [Apple Service Management](https://developer.apple.com/documentation/servicemanagement/) and [Apple's XPC service types](https://developer.apple.com/documentation/XPC).

## Synthetic-only development tests

```sh
/usr/bin/python3 -m unittest discover -s native/imessage-ping -p 'test_*.py' -v
/usr/bin/osacompile -o .build/imessage-ping/reply.scpt native/imessage-ping/reply.applescript
```

These tests create only synthetic, temporary databases; they never access Messages. They do not establish that live Messages metadata identifies the sender correctly, that Automation permission is attributed as expected, or that message delivery works.
