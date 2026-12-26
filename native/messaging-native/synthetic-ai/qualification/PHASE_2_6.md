# Phase 2.6 developer console and offline reliability

December 15, 2026. Branch `freebuff/phase25-review`. This phase fixes two
confirmed console defects and extends the offline tools. No model ran. No
message was sent. No permission changed. No cost was incurred.

## Confirmed defects

### Defect A: five ASKs displayed five exchanges

Reproduction at `15087f4`:

```sh
printf 'ASK one\nASK two\nASK three\nASK four\nASK five\nSTATE\nQUIT\n' > /tmp/five.txt
sh native/messaging-native/synthetic-ai/qualification/pilot-console.sh --script /tmp/five.txt
```

The console said 5 exchanges. The policy keeps 4 complete exchanges.

Root cause: the console kept its own display list. It appended an exchange
after each reply. That list did not apply the route's exchange or byte eviction.

Fix: `SyntheticMessagingRoute.committedHistory()` returns a read-only copy of
the committed context. The console reads that copy for `STATE`, `HISTORY`,
`STATUS` and `LIMITS`. The console keeps no second conversation model.

After the fix the same input shows 4 exchanges: `two`, `three`, `four`, `five`.
Seven ASKs keep `four` to `seven`. A 400-byte turn followed by a 200-byte turn
keeps 1 exchange.

### Defect B: `ASK RESET` reported a refusal and kept stale state

Root cause: `ASK RESET` was parsed as an ASK with the prompt `RESET`. The
provider had no fixture answer, so the request was refused. The context stayed
unchanged.

Fix: `RESET`, `ASK RESET` and `AEGIS ASK RESET` take the same reset path. Reset
clears the route context and the displayed history. It sends no reply and
creates no exchange. Replay protection stays active. A repeated reset is safe.
The console stays usable.

A reset during a pending request invalidates the generation identifier. A late
callback cannot commit history or add a reply.

## Conversation state audit

The route is the only owner of committed context. The console only reads it.

- Admission checks the sender, frame, input bytes, tokens and memory pressure
  before any provider call.
- The reply commits only after response validation and a confirmed cleanup.
- A timeout, cancellation, invalid reply, oversized reply or cleanup failure
  commits nothing.
- History eviction removes complete exchanges only.
- Event storage is bounded. The console caps each input line at 2048 bytes.
- Synchronization uses one `NSCondition` and an event counter. There is no
  polling loop.
- Reset and completion share the same lock. A late completion cannot write
  after reset or shutdown.
- PING never starts inference and never changes context.
- Invalid input increments the command and invalid-input counters and commits
  nothing. It never adds a reply.

## Developer console

Start:

```sh
sh native/messaging-native/synthetic-ai/qualification/pilot-console.sh
```

Commands: `PING`, `ASK <text>`, `RESET`, `STATE`/`STATUS`, `REPLAY`, `HELP`,
`QUIT`/`EXIT`, `HISTORY`, `LIMITS`, `METRICS`, `DIAGNOSTICS`, `SESSION`,
`CHECK`, `CLEAR`, `VERSION`, `PROVIDERS`, `PROVIDER <id>`, `SCENARIOS`,
`SCENARIO <id>`, `CAPABILITIES`, `CAPABILITY <id>`, `SIMULATE <id>`.

- `STATUS` shows the mode, provider, committed count and disabled real inference.
- `HISTORY` numbers only retained exchanges and shows an empty state.
- `LIMITS` reads the live constants from the context, budget and console code.
- `METRICS` is session-local. It shows counts and simulated latency.
- `DIAGNOSTICS` reports only information that exists. It does not invent timing.
- `CHECK` runs five internal consistency checks. It runs no external suite.
- `CAPABILITIES` lists 12 fictional capabilities. `CAPABILITY` shows one
  description. `SIMULATE` returns fictional data and states that no real action
  occurred.

Presentation: cyan headings, muted secondary text, green success, amber warning
and red failure. Color appears only on a TTY. `NO_COLOR=1` and redirected output
are plain text. The console writes no control characters to logs. Every reply
follows the stable `SIMULATED REPLY:` marker.

## Deterministic providers

`ConversationProviders.swift` defines a small `SimulatedProvider` protocol. A
provider gets a prompt, an immutable history snapshot and the budget. It returns
one string or a typed error.

| Provider | Status | Purpose |
| --- | --- | --- |
| `fixture` | enabled | Fixture phrase recall. |
| `recall` | enabled | Answer from the bounded snapshot. |
| `fixed` | enabled | One fixed short reply. |
| `invalid` | failure fixture | Rejected separator. |
| `oversized` | failure fixture | 97 UTF-8 bytes. |
| `unavailable` | failure fixture | Provider error. |
| `timeout` | failure fixture | Deadline error. |
| `cancelled` | failure fixture | Cancellation error. |
| `delayed` | failure fixture | 300 ms delay for pending tests. |
| `cleanup-failure` | failure fixture | Cleanup category only. |
| `local-inference` | planned | Disabled. Needs a guarded runner. |

The console cannot select the planned provider. No provider reads Messages,
files, credentials or the network.

## Scenarios

`ConsoleScenarios.swift` defines 34 scenarios. 21 run real assertions in the
console. 7 name the signed suite. 3 name the parser suite. 3 name the route
suite. The console never marks an external scenario as passed. Scenario 31
covers the offline `AEGIS ASK CRIMSON` typed lookup and proves denied requests
never reach lookup. Scenario 32 covers natural-language lookups, follow-ups,
ambiguity, cancellation, stale data, denial and simulated enrollment refusal.
Scenario 33 runs 52 casual phrasing requests, including abbreviations, typos,
honorifics, teacher ambiguity, follow-ups and cancellations. Scenario 34 checks
context isolation, expired selections, unrelated raw messages, replay,
authorization and preview-only enrollment.

```sh
AEGIS > SCENARIOS
AEGIS > SCENARIO 21
```

Each run reports the expected result, the actual result, PASS or NOT RUN, and the
temporary-ledger cleanup result. The console test runs all 21 runnable
scenarios and requires 21 PASS lines.

Scenario 13 is a signed-suite case. The console fixture throws a timeout
category; it does not wait for a deadline. Scenario 22 is a route-suite case.
The route suite covers a real late callback after reset. Both are labeled
`NOT RUN` in the console with the exact suite command.

## Offline dashboard

`pilot-dashboard.py` makes one static HTML file. It embeds its CSS. It uses no
scripts, external fonts, trackers or network requests. All fields are escaped.

Sections: overview, evidence integrity, regression suites, conversation counts,
phase timings, failure analysis and readiness checklist. Missing phases show a
dash. Zero shows zero. Live values stay `BLOCKED` or `UNKNOWN` and never inherit
simulation success. Exported HTML contains no log paths, prompts, replies or
sender identifiers.

## Test orchestration

```sh
sh native/messaging-native/synthetic-ai/qualification/pilot-offline.sh --full
```

Modes: `--full` (default), `--quick`, `--diagnostics-only`, `--console-tests`
and `--report-only`. Each run gets a new directory under
`.build/pilot-runs/run-<time>-<pid>/` with one log per suite and
`summary.json` / `summary.md`.

The orchestrator:

- keeps a failed suite in the summary;
- marks skipped suites as `SKIP`, never `PASS`;
- copies the signed log only from the current run;
- removes a stale top-level log when the current run has none;
- writes readiness and the dashboard even when a suite fails;
- exits 0 for PASS or an intentional PARTIAL run and 1 for FAIL;
- runs the console demo with `NO_COLOR` and parses its fixed metrics line.

Readiness now has four separate levels: static, simulation, regression suite and
live deployment. The regression level needs a fresh orchestrator summary with
all required suites at PASS. A log alone can prove simulation readiness, but it
cannot prove the regression suite. Live deployment stays blocked.

## Evidence

Full run at this checkpoint:

| Suite | Result |
| --- | --- |
| diagnostics parser | PASS, 15 tests |
| readiness parser | PASS, 16 tests |
| dashboard | PASS, 7 tests |
| orchestrator | PASS, 6 tests |
| console | PASS, 17 scenarios |
| route suites | PASS, 10 suites |
| signed mock | PASS, 21 request records |
| signed log parse | PASS, strict |
| readiness report | PASS, static/simulation/regression READY |

The console demo recorded 14 commands, 1 PING, 8 ASK, 9 replies, 1 reset and 1
replay refusal. It retained 4 exchanges, evicted 1 and exercised recall before
and after reset. The final dashboard reported 9 suites passed, 0 failed and 72
known checks across 7 suites. The signed suite has no stable check count. The
dashboard labels that count unknown.

## Limits and blockers

- The console exercises the synthetic route. It is not the signed app.
- Signed-suite scenarios 14-18 and 27 need the signed mock suite.
- Parser scenarios 24-26 need the parser suite.
- Scenario 10 needs the route suite. Invalid UTF-8 cannot enter a Swift `String`.
- No real tokenizer, model, Messages database, secondary account or launchd job
  was used.
- Live deployment needs a new signed candidate and separate approval.

## Privacy and resources

Nothing was installed or downloaded. No model was loaded. No inference ran. No
message or email was sent. No privacy permission, Login Item or launchd job
changed. No credential was read or written. All test artifacts are under
`.build/`. Temporary ledgers are removed by the console and by each test.
