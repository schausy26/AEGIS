# Phase 3.5 production-readiness assessment

Date: 2026-12-16
Branch: `feat/crimson-imessage-lookup`
Checkpoint before this phase: `7fc3aba` (Phase 3.1/3.2). Final code commit:
`226f60f` (Phase 3.3/3.4/3.5); a later docs-only journal update follows.

## Executive assessment

The offline, synthetic Crimson path is suitable for continued supervised
simulation. The live read-only Crimson provider is **not implemented or
activated**. Experimental inference is **disabled by default** and has **no
demonstrated accuracy benefit** over the deterministic path on the 243-case
extended corpus: both modes scored 100% on observable reply, intent, date,
teacher, title, context and clarification checks, while hybrid added model
calls and higher p95 latency. Model-only mode from Phase 3.0 was unsafe
(73.1%). Do not enable model interpretation in production.

Nothing in this session changes the command center production route, Messages
access, Crimson Hub access, enrollment, or deployment. Live functionality is
not authorized and remains blocked.

## Phase status

| Phase | Status | Key evidence |
| --- | --- | --- |
| 3.0 local inference qualification | Complete (prior commit `e85bd44`) | adapter/parser checks, 52-case matrix, model-only unsafe, hybrid no gain |
| 3.1 hybrid intelligence | Complete locally, disabled by default | `CrimsonHybridPipeline.swift`, admission gate, budgets, watchdog, cancellation, fallback, scripted checks |
| 3.2 Crimson reliability | Complete locally | word/phrase matching, typo resolution, relative dates, 300 s expiry, ordinals to 9th, Unicode clipping, natural bounded replies |
| 3.3 security and resilience | Complete review and regressions; known service risks remain | `PHASE_3_3_SECURITY_REVIEW.md`, 94/94 harness checks, adversarial probes |
| 3.4 comprehensive qualification | Complete locally with installed 4B model | 243 distinct synthetic cases, 167 transcripts, 2 runs per mode, report in `.build/crimson-extended-qualification/report.json` |
| 3.5 deployment readiness | Assessment and design complete; live provider not activated | this document |

## Proposed production configuration (not active)

- `crimson.lookup.enabled = false` (offline simulation default).
- `crimson.liveProvider.enabled = false`; changing it requires explicit
  operator approval and a separate reviewed change.
- `crimson.inference.enabled = false`; model path is experimental only.
- Deterministic-only baseline: fixed numeric loopback provider is not called
  when inference is disabled.
- If inference is ever enabled for evaluation: 4B model only, reasoning effort
  `none`, max 160 output tokens, 5 s timeout, 4096-byte payload budget, 4 recent
  turns, max 1 concurrent call, max 2 queued callers, strict schema, no tools,
  no stream, temperature 0.
- Reply cap remains 96 UTF-8 bytes. No credentials in files; any future secret
  uses macOS Keychain. Logs contain categories and metadata only, never raw
  private messages, cookies, credentials, or model hidden prompts.

## Future live read-only Crimson provider design (not activated)

1. Define a narrow `CrimsonScheduleProvider` protocol that returns the
   existing typed `CrimsonResult` states: `RESULT`, `PAGE_OUT_OF_RANGE`,
   `NO_MATCH`, `NO_SESSIONS`, `DATE_NOT_DISPLAYED`, `AUTHENTICATION_REQUIRED`,
   `STALE`, `INVALID_DATA`, `PROVIDER_UNAVAILABLE`.
2. Source data only through an operator-approved read-only snapshot from the
   already reviewed dashboard parser (`sessions.mjs`/`dashboard.mjs` contract):
   date label, observed timestamp, sessions with title, teacher, room,
   availability and spots. No writes, enrollment controls, messages, cookies,
   session-token extraction, or credential collection.
3. Authentication must be operator-driven in a supervised local session.
   Credentials, if any are later required, stay in Keychain and are never
   written to project files or passed to logs or the model.
4. Validate every snapshot before formatting: date label, observed time, clock
   skew, staleness threshold, repeated/contradictory dates, session count, room
   optionality, availability enum, Unicode/control-character filters. Fail
   closed to `STALE`, `INVALID_DATA`, or `AUTHENTICATION_REQUIRED`.
5. Keep the fixed Node bridge boundary or an equivalent typed native parser.
   Do not add arbitrary shell, Lua, or JavaScript execution.
6. Run the provider only as a local, least-privileged component. Do not expose
   a port externally. The existing Magnitude loopback API is unauthenticated
   host-wide TCP; treat it as shared local infrastructure, never a trust
   boundary.
7. Gate live use with a kill switch (`liveProvider.enabled=false`), bounded
   request rate, bounded snapshot size, timeouts and audit metadata. Model
   interpretation must never execute a live lookup action, message, or
   enrollment.

## Required operator approvals (before any live work)

- Approval to access the live Crimson Hub read-only for a specific account and
  date range.
- Approval of authentication method and Keychain usage; no cookie or password
  collection without explicit target-specific approval.
- Approval of network destination and local process permissions.
- Approval of log retention/redaction and any shared-machine exposure.
- Separate approval to enable any inference provider in production; default
  remains disabled.
- Approval of deployment, rollback and monitoring owners. Operator absence is
  not approval.

## Deployment procedure (future, not executed)

1. Keep defaults disabled and land the live provider code behind an explicit
   flag with synthetic/recorded-sanitized tests.
2. Run the full offline regression suite shown below plus security review.
3. Build the signed app through the existing reviewed process; do not push or
   deploy without operator approval.
4. Enable on a supervised local account for one known synthetic or approved
   read-only snapshot; verify typed states, 96-byte replies, no writes, no
   messages, no enrollment, and clear diagnostics.
5. Monitor fallback/refusal categories and latency. Stop immediately on any
   authentication, stale-data, schema, privacy, or send-side-effect anomaly.

## Rollback procedure

- First action: set live provider and inference flags to `false` (kill switch).
- Deterministic offline path remains intact; no database schema or user-data
  migration exists in this work.
- Revert the scoped commits on the feature branch if code rollback is required.
  Do not reset or force-push shared history.
- Clear any in-memory selection context; restart the local app/service.
- Confirm the bridge returns to synthetic fixtures and that no live provider
  process, port, credential, or background loop remains.

## Unresolved risks

- Live provider authentication and browser snapshot path are unverified and
  unauthorized.
- Magnitude HTTP 400 `context_exceeds_memory` is intermittent and unresolved.
- Magnitude loopback is unauthenticated and reachable by other local accounts.
- Model-only inference is not safe; hybrid gives no measured gain over
  deterministic handling on synthetic cases and adds latency/timeouts.
- Long-running behavior, memory pressure stress, and multi-user concurrency
  were not stress-tested beyond bounded scripted gates.
- Port 10100 service lifecycle is outside AEGIS control; wrong model or
  service downtime must continue to fall back or refuse safely.

## Extended qualification results (243 distinct cases, 2 runs per mode)

Final report: `.build/crimson-extended-qualification/report.json` (checkpoint
`226f60f`, model `hf:unsloth/Qwen3.5-4B-MTP-GGUF/Qwen3.5-4B-UD-Q4_K_XL.gguf`).

| Metric | Deterministic | Hybrid (disabled default; harness enabled) |
| --- | --- | --- |
| Reply accuracy | 486/486 (100%) | 486/486 (100%) |
| Exact intent accuracy | 100% | 100% |
| Date accuracy | 100% | 100% |
| Teacher accuracy | 100% | 100% |
| Title accuracy | 100% | 100% |
| Context preservation | 100% | 100% |
| Clarification accuracy | 100% | 100% |
| False success claims | 0 | 0 |
| Model calls / accepted | 0 / 0 | 16 / 0 |
| JSON validation success / failure | 0 / 0 | 13 / 0 |
| Provider failures (http_400) | 0 | 3 |
| Repeated-run consistency | 100% | 100% |
| Latency p50 / p95 | 30.1 ms / 40.3 ms | 30.0 ms / 37.2 ms (max 1,217 ms) |
| Deterministic fallback | 9/9 scripted failure categories | 9/9 |

The hybrid model calls occurred on cancel/orphan-style prompts that the
deterministic path intentionally leaves unrelated. All 13 valid model outputs
failed the deterministic active-context guard; 3 provider HTTP 400 failures
fell back safely. Latency figures are single-machine observations and were not
a controlled performance benchmark.

## Offline verification at handoff

- `local-inference-qualification.sh --skip-live`: 97 checks passed, 0 failed;
  scenarios 33 and 34 PASS.
- `test-pilot-console.sh`: 18 checks and 21 console scenarios PASS.
- `node --test native/crimson-hour/test/*.mjs`: 13 passed.
- `pilot-offline.sh --full`: Final PASS (fresh offline evidence); Static READY,
  Simulation READY, Regression suite READY, Live deployment BLOCKED. Signed mock
  PASS in 57.2 s.
- `npm run build`: exit 0 (chunk-size warning only).
- `cargo test --locked --manifest-path src-tauri/Cargo.toml`: 19 passed, exit 0.
- `git diff --check`: clean at commits `7fc3aba` and `226f60f`.
