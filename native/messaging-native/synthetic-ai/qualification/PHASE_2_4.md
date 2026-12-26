# Phase 2.4 bounded conversational context

## Implementation and evidence

The route retains at most four complete exchanges or 4 KiB of text for the admitted one-to-one conversation. The synthetic counter budgets one token per UTF-8 byte and reserves system and role framing. Fitted context is at most 768 synthetic tokens and the response is at most 96 synthetic tokens. Old exchanges are evicted together. A replay-protected `AEGIS ASK RESET` clears the context and invalidates the pending result while the worker slot drains.

The fake adapter reports submitted, failed, or unknown. A successful on-time submission commits a fitting complete exchange. Failed, unknown, and late submissions commit nothing and their GUIDs stay consumed. The route rechecks replay identity, context epoch, and deadline before submission. PING remains responsive during inference. The separate `AEGIS-CONTEXT/1` envelope carries prompt, complete pairs, deadline and an opaque request ID over the unchanged reciprocally pinned transport. Responses require matching correlation and confirmed cleanup.

- Ten route suites passed, including recall, isolation, reset during inference, concurrency, replay, UTF-8 limits, deadlines, and delivery outcomes.
- Signed UID 501 IPC passed two-turn recall, wrong UID and CDHash controls, bad correlation and cleanup refusal, and teardown. Earlier cross-account attempts missed the client connection window and removed their sockets on timeout.
- The qualification mock lifecycle suite, frontend build and 19 offline Cargo tests passed. The frontend reported its existing bundle-size warning.

The [signed Phase 2.5 candidate and runbook](PHASE_2_5.md) cover the next cutover. Its real tokenizer, model, Messages preflight, and send path remain unexercised.

### Verified disposable cross-account run

On December 11, 2026, the signed UID 501 server and signed UID 502 client completed the disposable test. The server rejected an actual UID 501 connection and the unpinned client, then confirmed the authenticated v2 exchange, wrong expected UID and CDHash controls, malformed/expired/disconnected requests, concurrent request refusal, and the two authenticated context frames. The UID 502 operator confirmed the complete client suite, including two-turn recall, negative identity controls, concurrency, replay protection, and socket removal. The process observer and a repeat check found no fixture process or socket. Production Fixed Ping stayed at UID 502, PID 1701, with CDHash `18ab3e0063c642b7a02989b93c4329cbe004cc9e`.

The tested stage is `/Users/Shared/AEGIS-phase22.8A3yp9TY`. Its server, client and unpinned control CDHashes are `4103d0c0142aff019147ad9d1d04acd41956385a`, `91a1b8636ae84df2007b8044fd10e6b7b8a50590` and `2ec9156e0daddc7a381879bd56d7f0bbc9d92393` respectively. The UID 501-owned stage and executables were mode `0700`. The only additional UID 502 rights were stage search, server read and readextattr, and client/control read, execute and readextattr. The server published a UID 501-owned `0600` socket with a single UID 502 write ACE, verified after READY. For a separately approved repeat, start the UID 501 peer only after UID 502 is ready.

```sh
/Users/Shared/AEGIS-phase22.8A3yp9TY/server 91a1b8636ae84df2007b8044fd10e6b7b8a50590
```

Under UID 502, within 120 seconds of READY:

```sh
/Users/Shared/AEGIS-phase22.8A3yp9TY/client
```

Require `client_authenticated_context_recall`, `client_suite`, `server_authenticated_context`, `server_suite`, and socket cleanup. This stage uses an isolated replay fixture and deterministic mock.

## Scope

Extend the disabled-by-default synthetic `AEGIS ASK` route with multi-turn context. Use synthetic input, an isolated replay ledger and a fake outgoing adapter. Keep the installed Fixed Ping and its replay state outside the test. Keep real iMessage, tool calls, desktop control, and model activation outside this implementation phase.

## Implementation sequence

1. Own context on the UID 502 routing side, keyed by the already-authorized one-to-one conversation. Use an in-memory store with one active conversation and a maximum of four complete user/assistant exchanges or 4 KiB of history. Retain the existing 1 KiB per-text bound, evict oldest complete exchanges, and discard context on process exit or an authorized synthetic reset. Use an in-memory epoch so a delayed callback cannot restore cleared context.
2. Reuse the route's sender checks, replay claim and one active inference slot. Keep fixed PING on the routing path. Reuse the earlier record and prompt-building logic only where it preserves pairwise eviction and safe role boundaries. Place structured history in a dedicated versioned request over the existing authenticated framed transport if it cannot fit the current text envelope. Keep old frame meanings. Validate roles, alternation, byte limits, and correlation on both peers. Reject reserved Harmony markers in any supplied turn. UID 501 should hold only the request snapshot and return no durable context.
3. Keep the pinned runner, guardian, activation proof, authenticated Unix sockets, and cleanup requirement. For a future gated real test, budget at most 768 formatted input tokens of the 1,024-token context, including system and role framing, with a 96-token generation cap. Trim whole old exchanges using the pinned tokenizer and reject a new prompt that cannot fit. Start from the documented 45-second caller budget and reserve cleanup and response time. Admit a single model worker and refuse model startup under elevated memory pressure.
4. Commit the new exchange on UID 502 only after the authenticated response matches the request, cleanup is confirmed, and the fake adapter succeeds within the deadline. Check replay identity and the context epoch immediately before the fake send. Refusals, duplicates, timeouts, cancellation, stale responses, and uncertain adapter outcomes produce no context commit or retry. Keep GUIDs, chat identifiers, prompts, and replies out of diagnostics.

## Acceptance and approval

Use the deterministic mock to verify sequential recall, isolation from another or unauthorized chat, exchange eviction, Unicode and reserved-marker limits, reset during inference, replay protection, delivery failures, wrong or stale correlation, cancellation, expiry, and responsive PING. Require one simulated reply per accepted success. Require zero send attempts for pre-delivery failures. Run a disposable cross-account integration test with reciprocal audit-token and exact CDHash checks.

Any real-model follow-up needs separate approval. It should use one bounded synthetic multi-turn session to check context fit, latency, and cleanup. Collect sampled resident and footprint metrics, memory pressure, compressor and swap counters during the run, and Metal attribution if available. Check executable mappings separately from mapped data before proposing live integration.
