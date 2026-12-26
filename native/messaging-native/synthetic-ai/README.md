# Phase 2.1 synthetic AI messaging

- Worktree `/Users/exampleuser/Projects/AEGIS/aegis-synthetic-ai-messaging`
- Branch `codex/synthetic-ai-messaging`
- Verified native baseline `de03a23cc0518b892ee757119f534ea35f85d9a1`
- Tested implementation `2f2f8c0935cf73a4898b81c7419bd594ab0d2391`

## Routing and isolation

The fixture runner compiles the synthetic router and reuses the native
authorization predicate and protected replay ledger. It supplies generated
message candidates, a deterministic single-turn responder, an owner-only
temporary SQLite ledger, and an in-memory fake sender. The responder and fake
sender are reachable only from the synthetic build. The installed app retains
its verified fixed-ping behavior. Production polling and ping cooldown remain
covered by the native listener regression.

With ASK explicitly enabled in the fixture, the exact `AEGIS ASK ` prefix
selects the text route after sender, direction, service, GUID, and one-to-one
conversation checks. Both prompts and replies have a 1,024 UTF-8 byte limit.
Empty text, control characters, line separators, and model role delimiters are
rejected. The fake sender gets the configured fixture recipient. Diagnostics
carry fixed event categories only. Replay storage contains GUID digests.

The routing queue serializes intake, replay admission, and simulated sending.
The mock runs on a separate worker, with one physical request slot and no
backlog. A valid, authorized ASK consumes its GUID before scheduling. Busy,
stale, and failed requests stay consumed and receive no automatic retry.
A monotonic deadline starts at intake, with a two-second default. Expiration
discards the result and retains the worker slot until the mock returns. The
router rechecks replay identity and the deadline before simulating a reply.
PING bypasses the AI slot and uses the same authorization and replay checks.

## Verification

```sh
native/messaging-native/synthetic-ai/test.sh
```

All six synthetic suites passed on macOS 27.2. They verified default gating,
authorization and input checks, concurrent duplicate rejection and replay
after reopening the ledger, PING during a stalled and logically expired mock,
provider and output failures, category-only diagnostics, and unsafe replay
state before admission or after inference. A successful request made exactly
one fake send. Rejected, expired, and failed requests made zero. The fixture
uses a canonical temporary path for SQLite's no-symlink open. The first run
exposed a path alias failure before fixture admission. The corrected run
passed. The existing 54 native regression checks also passed across policy,
reader, replay ledger, protected state, and listener integration suites.

PID 70802 remained active under UID 502. The installed app still verified with
CDHash `18ab3e0063c642b7a02989b93c4329cbe004cc9e`.

## Remaining work

The fixture covers single-turn routing and fake send attempts. Real
inference, cross-account IPC, and Messages delivery require separate
verification. Expiration suppresses delivery while a stalled mock drains.
Production process cancellation and cleanup belong to the supervised backend.
The next phase can use disposable signed clients and a mock backend to verify
cross-account authentication, framing, deadlines, and cleanup. The installed
model executable's CDHash mismatch remains a gate for any later real
inference session.
