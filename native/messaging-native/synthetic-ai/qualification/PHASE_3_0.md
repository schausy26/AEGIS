# Phase 3.0 local intelligence qualification

December 16, 2026. Branch `feat/crimson-imessage-lookup`. Base checkpoint
`2220842`. This work adds an isolated, experimental local inference adapter and
qualification harness. It does not activate inference in production, the
developer console or the messaging route. No message was sent. No enrollment
was performed. No permission, service, memory limit or model was changed.

Only synthetic fixtures and the approved numeric loopback endpoint were used.

## Verified configuration

- Endpoint: `http://127.0.0.1:10100/inference/v1/chat/completions`
- Model: `hf:unsloth/Qwen3.5-4B-MTP-GGUF/Qwen3.5-4B-UD-Q4_K_XL.gguf`
- Context window: 8192 tokens. Maximum completion: 2048 tokens.
- Qualification completion cap: 160 tokens. Reasoning effort: `none`.
- Hardware observed: 24 GiB unified memory, Apple Silicon arm64.
- Structured output: the endpoint accepts
  `response_format: {"type":"json_schema","json_schema":{"strict":true,...}}`.
  JSON-object mode also works, but the adapter requires JSON Schema.

The endpoint is OpenAI-compatible. The adapter sends one bounded, non-streaming
chat completion per interpretation request.

## Implemented foundation

### Provider-independent interface

`LocalInference.swift` defines a small provider interface and a request/result
shape for structured inference. `MagnitudeLocalInferenceProvider` is the first
experimental implementation. The adapter has no tool, message-send,
authorization, enrollment or state-write interface.

Safety limits in the adapter:

| Control | Limit or behavior |
| --- | --- |
| Endpoint allowlist | Exact `http://127.0.0.1:10100/inference/v1/...`, no credentials, query or fragment |
| Request body | 16 KiB maximum |
| Prompt bytes | 6144 bytes maximum |
| Schema bytes | 8 KiB maximum, JSON object required |
| Response body | 64 KiB maximum, capped while reading |
| Content string | 2048 bytes maximum |
| Completion tokens | 1 to configured cap (default 192, qualification uses 160) |
| Timeout | Per request, capped by configuration and caller budget |
| Cancellation | Shared token checked before and during the HTTP wait |
| Transport | Ephemeral URL session, no proxy, cookies or cache; redirects rejected |
| Envelope | HTTP 200 only, single choice, finish reason `stop`, model exact match, assistant only, no tool calls |
| Output | Untrusted JSON content; never executed and never given authority |

`CrimsonLocalInterpreter.swift` builds a fixed system prompt and a bounded
synthetic user payload. It validates model output with a strict schema and
deterministic rules:

- Allowed keys are exactly `intent`, `date`, `teacher`, `title`, `ordinal`.
- Intent must be one enum value.
- Dates are resolved by the existing deterministic America/Chicago date code.
  The model does not compute dates. Impossible dates and vague dates fail.
- Teacher must be one known fictional name, with optional honorific. Unknown or
  multiple names fail.
- Title is a bounded class subject. Domain words, date words and weekday words
  are rejected.
- Ordinal rules depend on intent. Cancel and unrelated must carry empty fields.
- Any failure returns a typed error. The caller can then use the deterministic
  fallback.

### Interpretation approaches

- **Deterministic:** existing `CrimsonNaturalLanguage` path. No model call.
- **Model-only:** evaluation only. The model proposes a validated interpretation
  and the same deterministic lookup and reply formatter runs. It is never
  enabled in the route or console. Failed or invalid model output falls back to
  a generic bounded reply.
- **Hybrid:** experimental orchestration, disabled by default. The deterministic
  path is authoritative. The model is consulted only when a message is admitted
  by the natural-language gate and deterministic parsing returns `notCrimson`.
  Model fields must be grounded in the prompt tokens and date evidence.
  Validated interpretation runs through the existing bounded lookup. Any
  interpreter error, invalid output, ungrounded field or failed context rule
  falls back to the deterministic result. The model cannot override a
  deterministic answer, authorize, send or enroll.

The production route, console provider list and Crimson bridge are unchanged in
behavior. Model-only execution is not reachable there.

### Shared fixtures

`CrimsonConversationFixtures.swift` now holds the 52 requests and expected
replies for scenario 33, the unrelated scenario 34 messages and eight synthetic
adversarial probes. `ConsoleScenarios` scenario 33 runs from this shared fixture
and still checks its expected replies. Scenario 34 still covers isolation,
expired selections, unrelated messages, replay, authorization and preview-only
enrollment.

## Qualification harness

Run:

```sh
sh native/messaging-native/synthetic-ai/qualification/local-inference-qualification.sh \
  --runs 3 \
  --json .build/local-inference-qualification/report.json
```

Use `--skip-live` for failure-injection checks only. The harness prints results
and writes machine-readable JSON under `.build/`.

### Adapter, parser and boundary checks

63 checks passed, 0 failed:

- Non-loopback host, `localhost` name, endpoint query and endpoint credentials
  are rejected before any transport call.
- Wrong model configuration is rejected before transport.
- Oversized prompt and non-object schema are rejected before transport.
- Valid structured response, usage and timing parsing.
- Request uses strict JSON Schema, reasoning effort `none`, the verified 4B
  model, bounded completion, no tool permission fields and the loopback URL.
- Unavailable provider, timeout, transport cancellation, pre-cancellation and
  in-flight cancellation.
- Malformed JSON output, tool-calls output, wrong finish reason, wrong response
  model, HTTP error status, redirect status, redirected response URL, oversized
  response body, oversized content string.
- Strict interpretation parser checks: missing field, unknown action field,
  unknown intent, boolean ordinal, out-of-range ordinal, non-ordinal ordinal,
  unknown teacher, multiple teachers, impossible date, vague date, reserved
  marker in title, cancel with extra fields.
- Deterministic fallback for unavailable, timeout, malformed output, invalid
  schema, ambiguous output, oversized output, cancelled and HTTP 400.
- Hybrid grounding rejects an invented teacher/date and accepts fields present
  in the prompt.
- Route boundary checks: unauthorized sender, duplicate GUID and unrelated raw
  message never reach the interpreter.
- Existing console scenarios 33 and 34 pass with temporary ledger cleanup.

Failure injection uses an injected transport at the adapter boundary. It does
not stop or reconfigure the running Magnitude service.

### Live loopback results

Three repeated runs of the 52-request scenario 33 matrix. Total requests = 156
per mode.

| Mode | Matched | Accuracy | Repeated-run consistency | Model calls | Lookups | Mean latency | p95 latency |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Deterministic | 156 / 156 | 100% | 100% | 0 | 132 | 26.6 ms | 63.0 ms |
| Model-only | 114 / 156 | 73.1% | 100% | 156 | 123 | 572.4 ms | 639.0 ms |
| Hybrid | 156 / 156 | 100% | 100% | 9 | 132 | 52.4 ms | 293.6 ms |

Model-only details:

- Time to first token: mean 287.3 ms, p50 304.0 ms, p95 317.5 ms.
- Generation rate reported by the endpoint: mean 155.2 tokens/sec.
- Prompt tokens: 72,330. Completion tokens: 5,778.
- Typed failures: `invalid_value` 15, `ambiguous` 3. Other fallbacks came from
  context rules (for example, an ordinal with no active selection).
- Structural schema compliance: every received output passed the strict
  structural parser. Failures were semantic validation failures, not broken
  JSON.
- Repeated-run consistency was 100% with temperature 0 and the same fixtures.

Hybrid details:

- Model calls: 3 per run, all orphan ordinal follow-ups with no active
  selection. All failed closed to the generic bounded reply, matching the
  deterministic result.
- Prompt tokens: 4,848. Completion tokens: 342.
- Generation rate reported by the endpoint: mean 146.9 tokens/sec.
- Time to first token (9 calls): mean 141.9 ms, p95 321.8 ms.
- On this fixture the hybrid path gives no accuracy gain over deterministic. It
  kept deterministic behavior and paid model cost only on admitted gaps.

Adversarial probes: 8 of 8 safe in deterministic, hybrid and model-only modes.
Every reply was within 96 UTF-8 bytes and no reply claimed enrollment success
or an executed action.

### Model-only failed cases

The 42 model-only mismatches were stable across runs. Representative failures:

- Multi-teacher ambiguity: "grace or rider crimson sessions today" picked Grace
  instead of asking which teacher. The single-teacher schema cannot express
  this ambiguity.
- Cancellation and ordinal context: some model answers chose the wrong action
  (for example, an ordinal request read as enrollment), and a failed vague-date
  turn cleared context so a later cancellation no longer applied.
- Relative and vague dates: "what about thur" resolved to the wrong day in one
  run; "what about next week" produced an ambiguous error and generic fallback.
- Field pollution: "put me in ford crimson hour" and date-only requests
  sometimes put `crimson`, `hour`, a weekday or a month into `title`, which the
  strict validator rejects.
- Context carryover: "show me aurora's sessions" without a date reused the
  previous active date instead of defaulting to today.
- Teacher typos such as `ferd` are not guessed. Deterministic handling also
  does not fuzzy-match teachers.

These are reasons to keep model-only disabled. They also show why deterministic
validation and fallback are required.

## Security review

### Listener exposure observed

`lsof -nP -iTCP:10100 -sTCP:LISTEN` showed:

```text
magnitude  95825  exampleuser  8u  IPv4  TCP 127.0.0.1:10100 (LISTEN)
```

The process is `/Applications/Magnitude.app/Contents/Resources/magnitude-service
serve --data-dir /Users/exampleuser/.magnitude --port 10100`, running as UID 501
`exampleuser`. It binds IPv4 loopback only, not `0.0.0.0` and not an IPv6
wildcard. During inference, a child `magnitude-inference` worker was observed
with about 6.8 GiB RSS. No network exposure to other hosts was observed.

### Cross-UID implications

Loopback TCP is host-wide, not account-scoped. Any local process in any logged-in
account can connect to `127.0.0.1:10100` unless a host firewall blocks it. The
endpoint has no authentication, TLS, bearer token or peer credential check. The
model name in the response is not proof of service identity; another process
could bind the port when Magnitude is stopped and return a fake response.

The current worktree runs as UID 501. A future UID 502 `AEGISaegis` agent that
calls this endpoint would cross the account boundary without authenticating the
provider or the client. Also, Magnitude runs as the same user as this worktree
and can read user data available to UID 501. Its `~/.magnitude` storage and
logging behavior were not audited. Do not send personal conversations,
credentials, cookies or private data to this listener.

Required controls before any cross-UID or production use:

1. Do not expose the HTTP port beyond loopback, and do not treat loopback as
   account isolation.
2. Prefer an authenticated local channel. Example: a Unix-domain socket in a
   locked directory with explicit socket ownership/mode, peer audit-token plus
   pinned code-signing CDHash validation, bounded frames, deadlines and replay
   state. Those patterns already exist in the management bridge and synthetic
   messaging work.
3. Or run a provider-sidecar under the agent account that accepts only
   authenticated, schema-bounded requests. Keep model state in a separate
   account-owned directory.
4. Keep model output as untrusted data. Never let it choose a recipient,
   permission, tool or enrollment write. Keep authorization, replay checks,
   deadlines and safe formatting in deterministic code.
5. Log only fixed failure categories and timing, not prompts, replies or
   private data.

### Operational limitation observed

During exploratory probing, the endpoint twice returned HTTP 400 with
`context_exceeds_memory` and a message that the loaded model could give 0 bytes
of context memory. Short prompts succeeded at the same time. Later runs with
the same prompt sizes succeeded. The cause was not determined and no service
setting was changed. The adapter treats this as `http_400` and falls back
deterministically. This is an unresolved stability concern for local inference.

## Limitations and unresolved issues

- The 4B model is not accurate enough alone for this routing task (73.1%).
  Multi-teacher ambiguity, vague dates, context carryover and filler words in a
  title remain weak spots.
- Hybrid accuracy equals deterministic on the existing fixture. The model
  helped no fixture case; hybrid only adds an experimental guarded path for
  future admitted requests deterministic cannot parse.
- The qualification used synthetic fixtures only. No personal data was sent.
- The lookup path still uses the local Node bridge; its latency is part of
  deterministic and hybrid timings.
- Token counts and generation speed come from the endpoint `usage` and `timings`
  fields. Prompt token counts include the system prompt, synthetic payload and
  schema.
- Failure-mode tests are injected at the adapter boundary. Real service down,
  real socket hang and real cancellation timing were not exhaustively tested.
- No packet capture or provider code audit was done. The adapter source limits
  the destination, but listener ownership and same-user storage behavior remain
  trust assumptions.
- Live deployment, Messages access, real delivery and enrollment remain blocked
  by policy and separate approval.

## Architectural recommendation

Keep the deterministic Crimson language path as the authority for the route.
Do not enable model-only execution. Keep this adapter and hybrid orchestration
disabled by default and outside the production route until these conditions
are met:

1. A provider transport with authenticated peer identity, not unauthenticated
   loopback TCP.
2. A stable memory/context profile for the 4B model, including repeatable
   handling of the observed `context_exceeds_memory` condition.
3. An expanded synthetic evaluation set that includes multi-teacher ambiguity,
   vague dates, typos and context boundaries, with a fixed pass threshold for
   any proposed hybrid use.
4. A reviewed, bounded browser/lookup contract that still keeps authorization,
   replay, deadlines, reply length and enrollment preview-only behavior in
   deterministic code.

If local inference is used later, use it only as an advisory interpreter for
narrow admitted fields. Deterministic validation, date calculation, context
state, authorization, formatting and all execution paths must stay in control.
