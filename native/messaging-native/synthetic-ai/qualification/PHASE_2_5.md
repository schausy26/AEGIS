# Phase 2.5 diagnostic conversation pilot

## December 14 deployment status

**Ready for manual UID 502 no-send verification only.** No pilot backend is registered. The installed Fixed Ping signature matched CDHash `18ab3e0063c642b7a02989b93c4329cbe004cc9e`. Neither Fixed Ping nor a pilot process was visible in the UID 502 process list. The old PID 2877 had exited. UID 501 cannot inspect the protected listener lock. No listener was started or stopped in this pass. Check the lock under UID 502 before relying on production replies or planning any handoff.

```sh
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
```

One Fixed Ping holder plus its running status confirms the expected production state. No rows without warnings means there is no visible holder. Stop on an error, multiple holders or a different executable. A no-send preflight does not start a listener or restore Fixed Ping.

### Retired KtxYywrs run

The archived stage `/Users/Shared/AEGIS-phase25.KtxYywrs` passed UID 502 preflight and reached READY once. Its private metadata log contained READY and REFUSED_OR_STOPPED, with no request result. That is consistent with idle expiry and supplies no new inference evidence. Its job, PID 18939 group, IPC socket and model runtimes were absent. The residual activation socket matched the original device `16777233`, inode `10971916`, UID 501 and mode 0600. After checking the private parent, launchd registration, process group, Unix socket table and open handles, only that exact socket was unlinked. Both paths were absent afterward. The archived app and server still match `dc5a2119e6b7e35d82114afcf074bd5d46273310` and `4cd83a767bc07f681c52bb1561f802c9c0358f2b`. Preserve the old log and all signed artifacts.

### Earlier live trial

The jN0JwoKa trial completed one live PING. The first ASK received no reply and the backend logged only `phase25 stage=request result=REFUSED`. Authentication, model startup and generation were not independently confirmed. Recall was not attempted. The job was removed, both identified sockets cleared and the runtime and process scans were empty. Fixed Ping was then restored under UID 502 as PID 2877, before the later KtxYywrs handoff.

The previous one-shot job at `/Users/Shared/AEGIS-phase25.jN0JwoKa` is retired. Both earlier signed pairs remain archived. Its private log confirms READY and one undifferentiated REFUSED. PING takes the local route and does not test AI IPC. REFUSED establishes that the server accepted a connection. The old catch block covered setup through response write and routed recovery-required failures separately. It cannot establish that a peer authenticated, the runner started, or a completion was generated.

### Refusal investigation

- The first expanded signed mock run hit the real macOS pressure gate at level 2 before runtime admission. That earlier build required level 1. The revised policy admits that reading. The level during the earlier live ASK is unknown. A normal preflight reading can change before ASK.
- The earlier qualification benchmark used a string prompt. The pilot adds authenticated `/tokenize`, checks 1–768 token IDs, and sends that array to `/completion`. A bad status, payload or timeout can fail here. The pinned runner's real tokenizer path remains unverified.
- The model may generate up to 96 tokens. The wire and route separately enforce 96 UTF-8 bytes. A valid 97-byte mock answer was refused after cleanup. Keep both bounds. There is no evidence of the earlier answer's length.
- Reciprocal identity, frame validation, guarded startup, deadlines and response delivery remain possible failure points. No root cause can be assigned retrospectively. Do not retry a consumed request or read private data to diagnose it.

### Request phase timings

Each completed handler writes its result followed by a timing line in this format.

```
phase25 stage=request timings_ms auth=… request=… admission=… guardian=… handshake=… ready=… tokenize=… generation=… cleanup=… encode=… write=… total=…
```

All values are integer milliseconds from the monotonic uptime clock. Only fixed field names and numbers are written. The line never contains a prompt, reply, credential, message identifier, path, PID or error text. `auth` covers peer authentication. `request` covers frame read, context validation and the memory-pressure query and gate. `admission` covers runtime admission and runtime directory creation. `guardian` covers guardian spawn and identity verification. `handshake` covers key delivery and model PID verification. `ready` covers health polling and the key rejection probes. `tokenize` covers `/tokenize` and token bounds. `generation` covers the completion request, response read and answer validation. `cleanup` covers model teardown and runtime directory removal. `encode` covers the reply byte cap and JSON encoding. `write` covers the authenticated reply write. `total` covers the whole connection.

A refusal prints the same line after its refusal line. Unreached phases are omitted. The failing phase ends when teardown starts or, for early refusals, when the result is recorded. Durations are rounded down independently. Cleanup starts at a dedicated callback on both success and failure. The failure keeps its original step, so the refusal line still names the failing phase while cleanup is measured separately.

When inference fails and cleanup also fails, the refusal line adds `cleanup_reason=…`. The `reason=` field keeps the original inference category, so both categories stay separate. A cleanup failure that requires recovery still retires the backend, even when the original failure is the error that is thrown. A cleanup failure after a successful inference reports `reason=` from the cleanup category. Existing deadlines, reply and frame limits, authentication and pressure policy are unchanged. Timing output adds no new data path or permission.

The archived `KtxYywrs` build predates these fields. All timing evidence so far comes from signed synthetic tests.

### Offline simulation and diagnostics

> Phase 2.5 flow. Phase 2.6 supersedes the commands, artifact paths and
> readiness levels. Use [PHASE_2_6.md](PHASE_2_6.md) for current instructions.

Use this environment on UID 501 in this checkout. It needs no secondary account, no Messages access, no model and no new permission.

```sh
sh native/messaging-native/synthetic-ai/qualification/pilot-offline.sh
```

The command runs the deterministic parser tests, the readiness tests, the console test, the ten route suites and the signed mock suite, then prints a readiness report. It writes the route output to `.build/pilot-route-suites.log`, the full mock output to `.build/pilot-offline.log` and the report to `.build/pilot-readiness.md`. It installs nothing, registers no job and opens no network connection.

The signed mock suite scripts these sessions through the real route, replay ledger, context wire, handler, signed guardian and mock worker:

- One PING returns `AEGIS ONLINE` and never starts inference. A repeated GUID is refused as a duplicate and stays consumed.
- Three sequential ASK turns carry zero, one and two complete exchanges. The mock returns the stored fixture phrase only when the history contains it. A wrong sender is refused before inference. `AEGIS ASK RESET` clears the context, and the next recall returns no phrase.
- A UID 501 peer with the wrong code hash stops at `step=authenticate reason=signature`. No model starts and no bytes are returned.
- A fixture that holds its response past the five-second generation deadline produces `step=validateAnswer reason=timeout`. The line carries a measured `generation` and `cleanup` phase, no reply bytes and no retirement. The next admission succeeds.
- The earlier cases still cover pressure refusal, an empty tokenizer result, a 97-byte reply refusal, a dual failure with `cleanup_reason=recovery_required`, blocked admission and verified recovery.

#### Interactive simulator

The console uses the same synthetic route, bounded context, protected replay ledger and deterministic mock responder. It starts no model, opens no Messages database and sends no message.

```sh
sh native/messaging-native/synthetic-ai/qualification/pilot-console.sh
```

Type `PING`, `ASK <text>`, `RESET`, `REPLAY`, `STATE`, `HELP` or `QUIT`. Every answer starts with `SIMULATED REPLY:` and the banner says the session is a simulation. The console prints the route result, the context count used for the answer and a microsecond timing line for each command. `RESET` clears the simulated context. `REPLAY` resends the last accepted identifier and shows the ledger refusal without a reply. `--script FILE` runs the same commands from a file for a repeatable session. The temporary ledger is removed when the console stops.

`pilot-diagnostics.py` parses the fixed records and explains each category. It accepts only the documented steps, reasons and numeric phases, and it pairs each result with its timing line. A malformed, duplicate, unpaired or unknown field is an error, and the error names only the line number. A retirement is reported when `reason=` or `cleanup_reason=` is `recovery_required`. Use `--summary` for counts and `--json` for a machine-readable report.

```sh
/usr/bin/python3 -B native/messaging-native/synthetic-ai/qualification/pilot-diagnostics.py --strict .build/pilot-offline.log
```

`pilot-readiness.py` reports three separate levels:

- **Static readiness** checks the reviewed deadlines, limits, steps, phases, categories, connection window and runbook filters in this checkout. It does not prove that a request ran.
- **Simulation readiness** also needs a supplied log with at least one successful request and at least one refusal. Every record must be well formed and paired with its timing line. An absent, empty, truncated or malformed log fails this level, and the verdict then says NOT READY. Retirements are counted but not required.
- **Live deployment readiness** stays blocked by six external gates: the new signed stage, the UID 502 no-send preflight, the fresh pressure reading, registration, one approved PING and one approved ASK.

```sh
/usr/bin/python3 -B native/messaging-native/synthetic-ai/qualification/pilot-readiness.py --log .build/pilot-offline.log
```

The tool exits 0 only when static checks pass and the simulation evidence is sufficient. It never turns an empty or malformed log into a successful simulation verdict. The simulation proves handler and subprocess behaviour only. It cannot show real tokenizer output, real generation latency, Messages delivery or launchd supervision.

### Revised memory admission

The pilot checks the kernel reading after peer authentication and frame validation, before each model launch. Only normal (1) and warning (2) pass. Critical (4), mixed flags and unknown levels stop at `pressureGate`. Failed or malformed reads stop at `pressureQuery`. Both paths refuse before runtime admission and send no reply. Warning pressure can increase swapping or latency. This check is a snapshot at admission. It does not continuously monitor or interrupt an in-flight generation. All existing deadlines and cleanup requirements remain in force.

The superseded stage `/Users/Shared/AEGIS-phase25.oilHLzMu` passed the UID 502 no-send preflight according to the operator. Its app and server retain CDHashes `3b74d04e803bdb98c2497aa4585452b52ec157b4` and `83ed199530fbe8765faf76187e42ed0e012edd2e` and its job remains unregistered. Use only the new identity below for the revised policy.

### New signed candidate

Built from `679015d65f91db5f76e8bf29bfda7d6c1b39512f` on `codex/conversational-context`, including the three Freebuff commits `2b0cd5e`, `6e2eeec` and `9dbb4e6` integrated by fast-forward from `ab8c73c`. The signed stage is `/Users/Shared/AEGIS-phase25.1NoPGfMa`. The private plist is `/Users/Shared/AEGIS-phase25.1NoPGfMa/supervision/com.aegis.phase25.1NoPGfMa.plist`. The job was unregistered at staging and has never been started. No sockets or workers were present and the private log was empty. The previous app's grants do not establish this app's permissions.

| Artifact | Identifier | arm64 CDHash |
| --- | --- | --- |
| AEGIS Conversation Pilot.app | `com.aegis.phase25.pilot.1NoPGfMa` | `6dffc83ab36d6ff08f5a641111bc7eb7a3569a7f` |
| server | `com.aegis.phase25.server` | `28e810818a38bc399efd3f2849e33f5bd59bb35e` |
| guardian | `com.aegis.phase25.guardian` | `9a27fc8903bbff2c8bb2cef31366030dcc0916c4` |

UID 501 owns the stage, server, guardian and supervision directory (0700), plist and log (0600). UID 502 has list and search on the stage and read and readextattr on the server only. The app is readable and executable. Strict signatures, bundle identity, ad hoc signing, embedded server and guardian pins, private runner path components and pin, and the complete launchd plist including its app pin passed inspection. The pinned Ollama 0.40.21 runner retained CDHash `0f82e45f0ac6b8798d72d05be69e09580b0ead22`. The disk-only vendor and SHA-256 check passed. The existing model was neither copied nor loaded.

The application requires `--enable-conversation`, three preflight passes and manual Start pilot. The single-use backend requires activation proof and process-group containment. It allows 900 seconds to the first accepted connection, then 300 seconds between connections and four accepted connections total, including refusals. A PING does not consume a connection or reset the timer. A new candidate still needs its own authorized preflight and live validation.

### Offline evidence

Run from the conversational-context checkout on UID 501 with the existing offline caches.

```sh
q=native/messaging-native/synthetic-ai/qualification
sh "$q/test-pilot-diagnostics.sh"
sh "$q/../test.sh"
sh "$q/../ipc/test.sh"
sh "$q/test.sh"
/usr/bin/python3 -B "$q/test-readiness.py"
sh native/messaging-native/build.sh
cargo fmt --manifest-path src-tauri/Cargo.toml -- --check
cargo test --locked --manifest-path src-tauri/Cargo.toml
npm_config_offline=true npm run tauri build -- --debug --bundles app
```

All passed on the revised source. Only the mock build injects readings. The signed mock returned a correlated response after cleanup at both 1 and 2. It returned zero bytes for 4, 0, −1, 3, 5, 6, 8, Int32.max, a failed query and a short read. The staged backend retains the kernel query. No real inference or launchd registration was performed. The diagnostic socket-pair test verifies peer rejection, fresh state, timeout, redaction, recovery, numeric timings, failure-path cleanup attribution, the preserved failure step, dual failure categories and recovery retirement. Its injected clock makes duration assertions deterministic. The signed mock pipeline uses both ends of a private UID 501 socket in one test process, the pilot handler and separate signed guardian and fake worker. It verified pressure refusal, empty tokenizer refusal, token-array completion, zero reply bytes on refusal, a correlated 96-byte Unicode success, 97-byte rejection and readmission after cleanup. It now also scripts PING and three ASK turns with recall and reset, a wrong-code-hash refusal, and a generation timeout with measured cleanup. The parser read the resulting 21 request records with no malformed or unpaired line. The separate signed same-UID IPC suite, ten routing suites, mock lifecycle, cancellation, deadlines, guardian and worker failures, and readiness tests passed. The [earlier two-account fixture](PHASE_2_4.md#verified-disposable-cross-account-run) was not repeated.

Native preflight/helper checks, 20 policy, nine reader, seven replay, eight protected-state and ten listener checks passed. The transformed pilot SQL passed an in-memory synthetic check including ASK boundaries. The staged native executable passed its opt-in and compile-only reply self-test. Rust formatting, 19 Cargo tests, frontend and debug app builds passed with the existing frontend chunk warning. The generated transport, peer validation, guardian, activation, admission and SQL reader sources matched KtxYywrs byte for byte. The inference diff added only cleanup reporting callbacks and equivalent error routing.

The signed synthetic worker returned an empty token list and left an empty test-only directory in its private runtime. After reaping the worker and removing its socket, the unmodified guardian failed its final directory removal. The actual connection handler emitted `step=tokenize reason=frame cleanup_reason=recovery_required` and separate tokenizer and cleanup timings. It returned zero response bytes and propagated the retirement error to the caller. No generation, encoding or write phase ran. Further admission failed until the fixture verified its recorded runtime inode, removed the empty blocker and directory, then confirmed readmission. This tests the handler and signed subprocesses offline. No launchd job was involved. All 15 result and 15 timing lines passed the runbook filters in order. The filter regression also checks ordinary and dual refusals, malformed fields and unexpected metadata.

### Deployment boundaries

- All three staged executables are ad hoc signed and carry no entitlements, App Sandbox, or Hardened Runtime flags. The app contains `NSAppleEventsUsageDescription`. Grant Full Disk Access and Messages Automation to this exact app under UID 502 at the approved no-send preflight. The schema check prepares the actual read-only query without stepping it. The probes count accounts and eligible connected accounts. A hardened-release signing profile would need separate review of its Apple Events entitlement and new reciprocal pins. [Full Disk Access settings](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac) · [Messages Automation setting](https://support.apple.com/guide/mac-help/allow-apps-to-automate-and-control-other-apps-mchl108e1718/mac) · [Apple Events entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events)
- Both listeners open the existing `~/Library/AEGIS Ping Bridge/listener.lock` with a nonblocking exclusive `flock` before opening the same replay ledger. Ownership, modes, path/inode binding and ledger schema are checked. Synthetic tests verified refusal of a second holder and durable replay refusal across close and reopen. The shared production sender file and ledger were left unread during this review. On deployment, verify the actual holder from UID 502 at each handoff. Reopening Fixed Ping resumes the same ledger with a new cursor.
- The candidate SQL limits command text to incoming messages from the configured sender on iMessage and bounds command size. The routing policy independently requires exactly one linked chat and one matching participant before any inference or send. The client owns at most four complete exchanges within byte and token bounds in memory. Reset, replay, mismatched correlation or unconfirmed model cleanup cannot commit history. Backend history is request-scoped, and a failed or uncertain send never commits it.
- Authentication, readiness, tokenizer and generation, cleanup, and client return are capped against the same monotonic deadline. The trial allocates 3 seconds for admission and authentication, 25 for startup, 5 for tokenization and generation, 8 for cleanup, and 2 for response, with 2 seconds caller margin to 45. Input is capped at 768 model tokens and output at 96, plus the reply's conservative byte cap. Memory pressure must be normal or warning at admission. The candidate has one sequential worker slot and no hard RAM quota. Synchronous framework calls and an overrunning helper cannot be treated as an independently enforced 45-second OS wall-clock limit. The original refusal did not establish successful end-to-end timing.

## Approval and controlled cutover

Proceed below only with separate approval for the exact candidate's Full Disk Access and Messages Automation grants, temporary registration, real inference and live sends. Before registering, confirm both macOS accounts are ready. The first connection window starts at READY and cannot be renewed by kickstarting the single-use job. If it expires, keep or restore Fixed Ping and verify teardown. Leave Login Items alone.

**UID 502, verify and preflight.** Leave any running Fixed Ping instance alone. If Fixed Ping is offline, the no-send check can still run. Resolve production status separately before any live deployment. Verify the signature and app CDHash below. In System Settings → Privacy & Security → Full Disk Access, add the exact app path using the **+** picker. Launch the no-send mode, choose **Run preflight**, and allow Messages when prompted. Verify that Automation lists Messages under the pilot's entry. Require `Messages schema: PASS`, `Messages Automation: PASS`, and `Eligible iMessage account: PASS`. Quit the preflight. If any check fails, leave Fixed Ping running and stop.

```sh
app='/Users/Shared/AEGIS-phase25.1NoPGfMa/AEGIS Conversation Pilot.app'
[ "$(/usr/bin/id -u)" = 502 ] && /usr/bin/codesign --verify --deep --strict --arch arm64 -R '=identifier "com.aegis.phase25.pilot.1NoPGfMa" and cdhash H"6dffc83ab36d6ff08f5a641111bc7eb7a3569a7f"' "$app"
```

After verification and the approved app-specific Full Disk Access grant, run in the same Terminal.

```sh
/usr/bin/open -n "$app" --args --preflight-only
```

**Stop after no-send verification.** Require separate startup approval and a verified production listener with one lock holder before continuing.

**UID 501, exact preflight and registration.** Run the first block and stop on any mismatch. Require memory-pressure level `1` or `2` before starting. Stop on any other value or a query failure. Require an empty log, exact plist arguments and ACLs as above. The three arguments must be the absolute staged server path, `--approved-conversation` and the app CDHash. Require LaunchOnlyOnce true and KeepAlive, RunAtLoad and AbandonProcessGroup false. Require Phase23Containment to be a passive stream socket at the exact supervision/activate.sock path with mode 384 decimal (0600). The worker, runtime, and socket scans should be empty. The job should be absent.

```sh
stage='/Users/Shared/AEGIS-phase25.1NoPGfMa'
job='gui/501/com.aegis.phase25.1NoPGfMa'
plist="$stage/supervision/com.aegis.phase25.1NoPGfMa.plist"
/usr/bin/codesign --verify --deep --strict --arch arm64 -R '=identifier "com.aegis.phase25.pilot.1NoPGfMa" and cdhash H"6dffc83ab36d6ff08f5a641111bc7eb7a3569a7f"' "$stage/AEGIS Conversation Pilot.app"
/usr/bin/codesign --verify --strict --arch arm64 -R '=identifier "com.aegis.phase25.server" and cdhash H"28e810818a38bc399efd3f2849e33f5bd59bb35e"' "$stage/server"
/usr/bin/codesign --verify --strict --arch arm64 -R '=identifier "com.aegis.phase25.guardian" and cdhash H"9a27fc8903bbff2c8bb2cef31366030dcc0916c4"' "$stage/guardian"
/usr/bin/plutil -lint "$plist"
/usr/bin/plutil -p "$plist"
for artifact in "$stage" "$stage/server" "$stage/guardian" "$stage/supervision" "$plist" "$stage/supervision/qualification.log"; do /bin/ls -lde "$artifact"; done
"$stage/server" --check-runner
/usr/sbin/sysctl -n kern.memorystatus_vm_pressure_level
/bin/ps -axo pid=,uid=,pgid=,comm= | /usr/bin/awk '/\/(llama-server|model-fixture)$/ || /AEGIS-phase25\.1NoPGfMa\//'
/usr/bin/find /private/tmp -maxdepth 1 -user 501 -name 'aegis-model-probe.*' -print
/usr/bin/find "$stage" -maxdepth 2 -type s -print
/bin/launchctl print "$job"
```

After explicit approval and confirmation both accounts are ready, start once. Keep Fixed Ping running. Wait up to 20 seconds for a **new** READY line. Confirm the exact staged server path, UID 501, PPID 1, PGID equal to the kickstart PID, the same PID in launchctl, running state and `runs = 1`. Only after READY, check UID 501 ownership and mode `0600` on both sockets. Inspect ACLs separately. The activation socket must have no additional ACL. The application socket must have just one entry granting UID 502 write to connect.

```sh
(
set -eu
log="$stage/supervision/qualification.log"
test -f "$log" && test ! -s "$log" || exit 1
pressure=$(/usr/sbin/sysctl -n kern.memorystatus_vm_pressure_level) || exit 1
case "$pressure" in
  1|2) ;;
  *) exit 1 ;;
esac
/bin/launchctl bootstrap gui/501 "$plist"
pid=$(/bin/launchctl kickstart -p "$job")
for n in {1..100}; do
  /usr/bin/grep -qx 'phase25 stage=listen result=READY' "$log" && break
  /bin/sleep 0.2
done
/usr/bin/grep -x 'phase25 stage=listen result=READY' "$log"
/bin/ps -p "$pid" -o pid=,uid=,ppid=,pgid=,comm=
/bin/launchctl print "$job" | /usr/bin/grep -E 'state =|pid =|runs ='
/usr/bin/stat -f 'device=%d inode=%i uid=%u mode=%Lp type=%HT' "$stage/supervision/activate.sock"
/usr/bin/stat -f 'device=%d inode=%i uid=%u mode=%Lp type=%HT' "$stage/ipc.sock"
/bin/ls -lde "$stage/supervision/activate.sock"
/bin/ls -lde "$stage/ipc.sock"
)
```

Use macOS zsh. Record both socket device/inode pairs for teardown. On any failure or unexpected log line stop, leave Fixed Ping running, inspect the exact job and proceed to teardown if registered. Never reconnect to check readiness or automatically retry.

**UID 502, handoff only after separate live approval.** First use the lock command to identify the current Fixed Ping holder. Quit Fixed Ping with Command–Q. Repeat the lock command and require no rows or errors before opening the candidate. Keep the sender configuration and replay ledger intact. Choose Run preflight, require three PASS results, then choose Start pilot. Repeat the lock command. Require exactly one holder and match that PID to the staged candidate executable with `ps -p PID -o pid=,uid=,comm=`.

```sh
/usr/sbin/lsof -nP -a -u 502 "$HOME/Library/AEGIS Ping Bridge/listener.lock"
```

After confirming the lock is free and pressure is still 1 or 2, run separately.

```sh
/usr/bin/open -n '/Users/Shared/AEGIS-phase25.1NoPGfMa/AEGIS Conversation Pilot.app' --args --enable-conversation
```

Use the existing authorized one-to-one iMessage chat. Send one `AEGIS PING` and require exactly one `AEGIS ONLINE`. Before ASK, recheck pressure on UID 501 with `/usr/sbin/sysctl -n kern.memorystatus_vm_pressure_level`. Require a reading of 1 or 2 and a running job. For an approved diagnostic ASK, send one short synthetic request such as `AEGIS ASK Reply with only the word cobalt.` Never send credentials or personal data. Allow the 45-second caller deadline. Require one answer on the sending device and one CLEANUP_AND_RESPONSE_PASS. A backend success only confirms a response to the app. Stop after that diagnostic unless a recall trial was explicitly approved.

Read only fixed categories on UID 501. Use the diagnostic log in this stage. The separate Phase 2.3 observer targets an older benchmark job.

```sh
/usr/bin/grep -E '^phase25 stage=request result=(CLEANUP_AND_RESPONSE_PASS|REFUSED step=(configure|authenticate|readFrame|validateContext|pressureQuery|pressureGate|admission|guardianLaunch|guardianHandshake|modelStartup|tokenize|completion|validateAnswer|cleanup|encodeReply|writeReply) reason=(audit_token|peer_code|signature|pin|peer|timeout|frame|socket|path|process|recovery_required|invalid_response|response_size|decode|encode|other)( cleanup_reason=(process|recovery_required))?)$' '/Users/Shared/AEGIS-phase25.1NoPGfMa/supervision/qualification.log'
/usr/bin/grep -E '^phase25 stage=request timings_ms( (auth|request|admission|guardian|handshake|ready|tokenize|generation|cleanup|encode|write)=[0-9]+)+ total=[0-9]+$' '/Users/Shared/AEGIS-phase25.1NoPGfMa/supervision/qualification.log'
```

The first filter accepts successes and refusals with or without a secondary cleanup category. The second accepts only numeric durations for known phases and a total. Match the two streams in order for this sequential pilot. Stop if the counts differ.

The step describes the last operation entered. `modelStartup` includes health and key checks. `tokenize` covers the tokenizer HTTP call and token bounds. `validateAnswer` includes waiting for the completion. `encodeReply reason=response_size` identifies the independent byte cap. Either `reason=recovery_required` or `cleanup_reason=recovery_required` retires the backend. In a dual failure the primary step and reason remain visible. Stop on refusal, uncertain, missing, extra or unauthorized delivery, critical or unknown pressure, pressure query failure, unexpected process or lock, deadline or unconfirmed cleanup. Do not resend or edit the ledger.

## Rollback and teardown

1. On UID 502, quit the pilot with Command–Q and use the lock command above to verify the shared listener lock is free. Preserve sender configuration and replay state.
2. On UID 501, allow any in-flight work to drain and verify no guardian or model worker remains. Boot out only the exact registered pilot. If already absent, skip bootout and verify teardown. Require the job to be absent and the remaining scans to return no rows. If a socket remains, compare its type, owner, device and inode to the READY record and check for holders. Require separately reviewed cleanup. Never delete by path alone or signal a numeric PID.
3. On UID 502, run `/usr/bin/open '/Applications/AEGIS Fixed Ping.app'`. Use the existing permission check and manual Start if needed. Require one Fixed Ping lock holder and the fixed-ping running status. Preserve the Python fallback.

```sh
stage='/Users/Shared/AEGIS-phase25.1NoPGfMa'
/bin/launchctl bootout gui/501/com.aegis.phase25.1NoPGfMa
/bin/launchctl print gui/501/com.aegis.phase25.1NoPGfMa
/usr/bin/find "$stage" -maxdepth 2 -type s -print
/usr/bin/find /private/tmp -maxdepth 1 -user 501 -name 'aegis-model-probe.*' -print
/bin/ps -axo pid=,uid=,pgid=,comm= | /usr/bin/awk '/\/(llama-server|model-fixture)$/ || /AEGIS-phase25\.1NoPGfMa\//'
```

## Archived earlier attempt

The previous stage `/Users/Shared/AEGIS-phase25.K9KCVe3s` is archived. Its five-minute window expired. The job was already deregistered, the IPC socket and workers were absent, and UID 501 had no unfinished model runtime. The remaining activation socket matched device `16777233`, inode `10040504`, UID 501 and mode `0600`. After confirming no holder, only that stale socket was removed. Final inspection found neither socket. The archived app and backend signatures still match their prior CDHashes `ef238996be27f4437b2c02b3240769e3a6058399` and `fc848de91e3ac42d7ab4aa00fc5284062590fa63`. Fixed Ping remained active as UID 502, PID 44215. The operator confirmed it was the sole lock holder.
