# Phase 3.1 to 3.5 engineering journal

Started December 16, 2026 after checkpoint `e85bd44` (Phase 3.0).
Branch: `feat/crimson-imessage-lookup`. All work is local and synthetic.

## Verified start state

- Working tree clean at `e85bd44`.
- Phase 3.0 report exists at
  `.build/local-inference-qualification/report.json`.
- Magnitude listens on `127.0.0.1:10100` as UID 501. The 4B model is listed.
- Phase 3.0 evidence: deterministic 156/156, model-only 114/156 (73.1%),
  hybrid 156/156 with 9 model calls. Model-only is not safe to enable.
  The hybrid path gave no accuracy gain on the 52-case matrix.

## Ordered backlog

1. Phase 3.1: reusable disabled hybrid pipeline with bounded concurrency,
   backpressure, context budget, timeout/cancellation and deterministic
   fallback. Keep authority in deterministic code.
2. Phase 3.2: fix partial title matching, teacher typos, ambiguous teacher
   references, relative dates, context expiry, ordinal values, Unicode and
   reply-size behavior, and reply formatting. Preserve the 96-byte cap.
3. Phase 3.3: adversarial review and regression tests for injection,
   authorization, replay, concurrency, stale data, malformed output,
   provider failures and false success claims. Document cross-UID exposure.
4. Phase 3.4: 200+ distinct synthetic cases with multi-turn and adversarial
   coverage. Measure semantic accuracy, latency, fallback reliability and
   repeated-run consistency. Compare deterministic and hybrid.
5. Phase 3.5: production-readiness design for a future read-only live provider,
   approvals, rollback, unresolved risks, full diff review and regression run.
6. Extended review if time permits.

## Progress log

- [x] Start state verified; backlog set.
- [x] Phase 3.1: added `CrimsonHybridPipeline.swift` (disabled by default,
  bounded admission gate, request timeout watchdog, cancellation, payload and
  history budgets, deterministic fallback, grounded model field checks).
  Harness hybrid mode now uses the pipeline. Offline scripted checks cover
  disabled default, context budget, timeout/late output, provider failure,
  malformed schema, ungrounded fields, success routing, cancellation, bounded
  history and concurrency/backpressure.
- [x] Phase 3.2: fixed whole-word/phrase title and teacher filtering in the
  synthetic fixture bridge (verified pure modules unchanged); bounded fuzzy
  teacher typo resolution with filler-word exclusion; ambiguous teacher
  clarification preserved; relative dates extended (in N days/weeks, N days
  from now, this/last weekday); five-minute context expiry; ordinals through
  ninth/9th; natural reply rows/previews with grapheme-safe 96-byte clipping;
  updated shared fixtures and console tests. Offline qualification harness
  passes 84/84 checks (live inference skipped); Node bridge tests pass 13/13.
  Note: Phase 3.1 and 3.2 share the harness file and are committed together.

## Phase 3.3–3.5 progress

- [x] Phase 3.3: added observer hook for deterministic qualification
  diagnostics; 15 adversarial bodies; cross-responder isolation, forged
  history, prompt injection, unrelated admission, model enroll preview,
  action-field rejection, oversized output, HTTP 400/response-too-large/
  ambiguous fallback, stale-data checks. Documented Magnitude cross-UID
  exposure in `PHASE_3_3_SECURITY_REVIEW.md`.
- [x] Phase 3.4: added `CrimsonExtendedQualification.swift` and
  `crimson-extended-qualification.sh`. Corpus: 167 transcripts, 243 distinct
  cases (20 teacher, 14 typo, 34 date, 20 title, 18 intent, 15 adversarial,
  8 clarify, 108 multi-turn, 6 context-expiry). Two runs per mode with the
  installed 4B model. Fixed three defects found by corpus: two-word title
  term-fallback, pronoun availability follow-up, and "this <weekday>" title
  pollution. Added regression checks to the 97-check harness.
- [x] Phase 3.5: wrote `PHASE_3_5_PRODUCTION_READINESS.md` covering proposed
  config, future live read-only provider design (not activated), approvals,
  deployment, rollback and unresolved risks. Updated ARCHITECTURE.md.
- [x] Offline checks after Phase 3.3/3.4 changes: local-inference harness
  97/97 PASS; console 18 checks/21 scenarios PASS; Node bridge 13/13 PASS.
- [x] Final extended live run after commit `226f60f`: 243 distinct cases,
  167 transcripts, 2 runs per mode. Deterministic 486/486 and hybrid 486/486
  (100% reply/intent/date/teacher/title/context/clarification, consistency 1.0,
  false success 0); deterministic fallback 9/9. Hybrid: 16 model calls, 0
  accepted, 13 valid JSON rejected by active-context guard, 3 provider HTTP 400
  fallbacks; latency p50 30.0 ms / p95 37.2 ms (det 30.1 / 40.3), hybrid max
  1,217 ms. Report: `.build/crimson-extended-qualification/report.json`.
- [x] Final offline suite: `pilot-offline.sh --full` Final PASS (Static READY,
  Simulation READY, Regression suite READY, Live deployment BLOCKED; signed mock
  57.2 s); `npm run build` exit 0; Cargo 19 passed exit 0; console 18 checks/21
  scenarios PASS; Node bridge 13/13 PASS; harness 97/97 PASS.
- [x] Diff review `e85bd44..HEAD`: 17 files, 2,660 insertions / 195 deletions;
  no production route, credential, network exposure or live-access change.

Final local commits:
- `7fc3aba` Add disabled hybrid pipeline and Crimson reliability fixes
- `226f60f` Add Phase 3.3-3.5 security, qualification and readiness
- plus a docs-only journal/readiness update after `226f60f`.
