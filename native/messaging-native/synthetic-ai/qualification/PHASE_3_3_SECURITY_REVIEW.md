# Phase 3.3 security and resilience review

Date: 2026-12-16
Scope: Phase 3.0–3.4 experimental Crimson intelligence path. Synthetic data only.
Reviewer: local engineering session; no outside agents modified this tree.
No live Messages, Crimson Hub, enrollment, send, sudo, external network, or
other-UID probe was performed.

## Reviewed components

- `LocalInference.swift`: loopback HTTP adapter, strict structured request,
  response envelope validation, size limits, timeout, cancellation, redirect
  and proxy rejection.
- `CrimsonLocalInterpreter.swift`: JSON Schema and semantic validation,
  deterministic date/teacher/title validation, interpretation router.
- `CrimsonHybridPipeline.swift`: default-off configuration, admission gate,
  timeout watchdog, payload/history budgets, deterministic fallback, grounded
  field checks.
- `CrimsonNaturalLanguage.swift` / `CrimsonLookup.swift`: deterministic parsing,
  conversation binding, expiry, 96-byte reply boundary, preview-only enrollment.
- `native/crimson-hour/fixture.mjs` and bridge tests: synthetic read-only
  provider boundary. Verified pure modules `sessions.mjs` and `dashboard.mjs`
  were not changed.

## Findings and controls

| Area | Result | Evidence / control |
| --- | --- | --- |
| Prompt injection | No tool authority gained. | Model output is untrusted JSON only; schema has no action/tool fields; system prompt treats messages as data; deterministic router owns tools. 15 adversarial bodies plus injection regression check pass. |
| Authorization bypass | Blocked before intelligence. | Approved sender and replay ledger remain in `SyntheticMessagingRoute`; pipeline is not wired into production/console. Unauthorized and duplicate events are refused (scenario 34, harness boundary checks). |
| Cross-user context contamination | Blocked in Crimson state. | `CrimsonConversation` binds state to the exact last committed exchange; a fresh responder never sees another responder's selection; forged history clears context; context expires after 300 s. |
| Replay | Unchanged protection. | Existing protected ledger; pipeline has no external side effects; replay probes are refused. |
| Stale/invalid data | Fail closed. | Bridge returns `STALE`, `DATE_NOT_DISPLAYED`, `AUTHENTICATION_REQUIRED`, `INVALID_DATA`, `PROVIDER_UNAVAILABLE`; lookup tests and harness stale check pass. |
| Malformed/oversized model output | Fail closed. | Strict schema (`additionalProperties: false`), exact key set, range checks, 2048-byte content cap, 65536-byte response cap, 4096-byte prompt budget. Action-field and oversized-output tests fall back deterministically. |
| Provider unavailable / timeout / interrupted inference | Deterministic fallback. | Scripted failures `unavailable`, `timeout`, `cancelled`, `http_400`, `response_too_large`, `invalid_schema`, `invalid_value`, `ambiguous`, `malformed_response` all fall back; 9/9 fallback reliability. Late output after the watchdog is rejected as timeout. |
| Concurrent requests / backpressure | Bounded. | Default max 1 concurrent call, max 2 queued callers (configurable and clamped). Scripted 3-caller test admits one call, rejects excess with backpressure fallback, and keeps max active calls at 1. |
| Memory pressure | Bounded locally; service risk remains. | Request/history/response budgets limit client pressure. A transient Magnitude HTTP 400 `context_exceeds_memory` was observed in Phase 3.0, and one 5 s timeout was observed during an earlier 2-run extended live check, and 3 HTTP 400 provider failures during the final run; all fell back safely. No stress test was run. |
| Wrong dates / teacher identities | Rejected unless grounded. | Model dates re-resolved with deterministic Chicago clock; unknown teachers rejected; ungrounded fields rejected; typo resolution is deterministic and bounded; ambiguous teachers ask for one teacher. |
| False success claims | None. | Enrollment is a preview only and says `not enrolled`; forbidden success wording is checked; 0 false success claims in deterministic and hybrid extended runs. |
| Unrelated messages | Not admitted to lookup or model. | `mayBeCrimson` plus deterministic-first route; "What time is lunch?" reaches neither lookup nor provider. Enrollment-shaped unrelated text such as the school play stays ignored. |
| 96-byte / Unicode boundary | Preserved. | 96 UTF-8-byte cap retained; grapheme-safe clipping for long Unicode titles; corrupted or oversize replies finalize to a fixed safe refusal. |
| Partial title matching | Fixed. | Whole-word/phrase matching replaces substring matching; two-word title phrases no longer fall back to a single shared word (`robotics lab` no longer matches `Science Lab` on another date). |

## Magnitude cross-UID exposure

Observed on 2026-12-16:

- `lsof -nP -iTCP:10100 -sTCP:LISTEN` shows `magnitude` PID 95825 owned by UID
  501 (`exampleuser`) listening on IPv4 `127.0.0.1:10100`.
- `ps` shows `magnitude-service serve --data-dir ~/.magnitude --port 10100`
  under UID 501.
- `GET http://127.0.0.1:10100/inference/v1/models` returned the model list
  without any credential.

Finding MV-1: loopback TCP is host-wide and has no per-account isolation or
authentication. Any local process or local user account that can connect to
loopback can call the model endpoint, list models, and submit prompts. The
service is shared local infrastructure, not a security boundary. No other-UID
request was made because that is outside this session's authority.

Controls used here: send only synthetic data; keep the numeric loopback endpoint
fixed; never store credentials or cookies in requests; pin the 4B model ID;
bound requests and responses; keep inference disabled by default; do not expose
the port or add forwarding. Future production use should treat this endpoint as
untrusted shared infrastructure, run inference under the least-privileged
account that owns the service, disable it when idle, and consider a
per-account authenticated local socket if account isolation is required.

## Confirmed defects fixed with regression tests

1. Two-word title fallback matched a single shared word on another date.
2. Availability follow-ups containing pronouns (`is it still open`) failed to
   use the active selection.
3. `"this <weekday>"` left `"this"` in the title filter.
4. Earlier Phase 3.2 fix: substring matches inside words for titles/teachers.

## Residual risks

- Magnitude's intermittent HTTP 400 `context_exceeds_memory` cause is not
  resolved.
- Loopback Magnitude API is unauthenticated and host-wide.
- Live model quality was not used to override deterministic answers; hybrid
  gains on this synthetic corpus are zero because deterministic handling covers
  all cases.
- The 4B model service may be unloaded or loaded with another model; adapter
  rejects wrong model IDs.
- No adversarial test can prove absence of all future prompt-injection or
  parser defects. Re-run the suite after any model or bridge change.
