# Isolated hardening work

This branch is experimental and is **not an authenticated cross-user desktop controller**. The existing battery IPC remains UID-only and unchanged. Do not connect it to GUI actions. No service, Messages access, or background installation is provided.

`PeerIdentity.swift` obtains the peer audit token directly from a Unix socket and asks macOS Security to validate the running peer against a supplied code-directory hash. Tests check the current test binary, a wrong hash, malformed hash, and an actual different `/usr/bin/nc` process under the same user. This is not wired into the battery protocol, does not verify the appropriate user or audit session by itself, and is not proof against all impersonation techniques. In particular, connection-time identity alone does not establish who holds a socket later if a process delegates a descriptor. A production design needs mutually verified identity and UID on the **same connection**, trusted non-peer-controlled pins, deployment ownership, lifecycle and revocation rules, descriptor delegation and process-injection analysis, and independent review. Ad hoc hashes change with each build; no stable signing identity is installed.

`Policy.swift` and `PolicyTests.swift` use synthetic identities and messages. They test sender/peer flags, an exact fixture action and target, an explicit confirmation flag, a 60-second age limit, single-use nonce, and an in-memory 512-entry limit. The flags are inputs to the simulation, not authenticated evidence. The nonce set is not persistent or atomic with audit; restart and multi-process replay are unsolved. This is not authorization for any action.

Future message ingestion must wait for account activation and a reviewed integration that authenticates the actual message source and sender independently of message text, rejects unverified or forwarded identities, uses an explicit local allowlist, separates untrusted content from instructions, applies rate limits, and makes message identifiers and task admissions durable and atomic. Replies require an approved recipient and content policy and must not disclose raw screen content or credentials. No claim is made that a particular macOS Messages interface provides these guarantees. Target-specific native confirmation, one-use authorization, console-session verification, action/result audit, and safe cancellation remain required before desktop control.

The copied fixture branch has a unique bundle ID, uses the already-installed local `qwen3.5:9b`, caps capture retries at three, and reports categorized errors. Its model actions remain limited to the fixture itself. On November 14, 2026, three native local-model runs all captured the fixture, chose and executed the one permitted button press, and verified the changed state. One completed successfully; in the other two the model proposed a duplicate press after verification, which the native policy rejected. Whole-run metadata timestamps show approximately 9, 8, and 8 seconds, respectively. No capture retry was observed, so the retry behavior and underlying intermittent failure remain unverified. The small sample is not a reliability certification. No data or screenshots are sent to cloud services by this code. The localhost Ollama endpoint does not authenticate the server, so another local process could impersonate it and receive the fixture screenshot. The client validates responses, but this does not authenticate the server.

Verification commands (no dependency installation):

```sh
mkdir -p .build/cross-user
swiftc native/cross-user/PeerIdentity.swift native/cross-user/PeerIdentityTests.swift -framework Security -o .build/cross-user/peer-identity-tests
codesign -dv --verbose=4 .build/cross-user/peer-identity-tests 2>&1 | awk -F= '/^CDHash=/{print $2}' | xargs .build/cross-user/peer-identity-tests
swiftc native/cross-user/Policy.swift native/cross-user/PolicyTests.swift -o .build/cross-user/policy-tests
.build/cross-user/policy-tests
```

One synthetic text-only test of the locally running `qwen3.5:9b` returned the requested schema-valid fixture action in 4.78 seconds. That is one sample, not a reliability or screenshot-understanding result.

## Deterministic completion follow-up

The isolated controller now ends immediately when its native post-action goal check succeeds; it no longer asks the model to choose `finish` after success. The one-action limit remains enforced, and unit checks reject completion before action, completion without verification, repeated completion, and another action after success. Three local-model native samples produced two successful runs (approximately five and three seconds) and one failure before action because the fixture's own Accessibility target was unavailable. Both successful runs have exactly one `plan` event. No capture retry was observed. A new metadata-only category distinguishes the target lookup failure and recognized ScreenCaptureKit error codes, but the underlying intermittent failure remains unresolved. These tests were not cross-user and did not exercise the experimental identity or sender gate.

`AdmissionLedger.swift` is a separate, test-only SQLite experiment. It admits only a fixed fixture action, writes the admission and metadata audit event in one transaction, and rejects duplicate nonces across reopen and simultaneous connections. Tests also inject an audit-write failure and verify rollback. It does not authenticate its caller, enforce confirmation, manage secure database paths, provide retention or outcome records, or integrate with IPC. It must not be used as a production replay or audit boundary.
