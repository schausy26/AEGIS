# Personal-account local AI design

Status: design and dormant interfaces only. No model is enabled. No inference
runs. This document does not authorize execution.

## Goal

A user on the primary macOS account opens AEGIS, types a question and gets a
local model answer. The feature keeps a bounded conversation, shows readiness
and timing, resets safely and stops without leftover workers. It never needs
the secondary account or Messages.

## Non-goals

- No cloud fallback.
- No automatic model download or startup.
- No launch at login.
- No Messages access.
- No shell, plugin or arbitrary executable selection.
- No persistent personal memory in this phase.

## Reusable components

| Component | Reuse | Notes |
| --- | --- | --- |
| Pinned runner and vendor check | Yes | Same verified `llama-server`, CDHash and SHA-256. |
| Guardian and containment | Yes | Same spawn, identity check and process group. |
| Authenticated local IPC | Partly | Same socket and key pattern; remove the Messages sender rules. |
| Phase deadlines | Yes | Same monotonic budget and cleanup reserve. |
| Memory-pressure gate | Yes | Refuse critical or unknown readings before launch. |
| `SyntheticConversationContext` | Yes | 4 exchanges, 4096 bytes, 1024 bytes per turn. |
| `SimulatedProvider` boundary | Yes | A future provider implements the same typed interface. |
| `AssistantCapabilities` | Yes | Availability and risk metadata already exist. |
| Pilot app and launchd stage | No direct reuse | A personal mode needs its own signed stage and approval. |

## Proposed architecture

```text
AEGIS personal window (UID 501)
  -> ConversationController (bounded context, replay, reset)
    -> LocalInferenceProvider (typed, one request at a time)
      -> authenticated private socket
        -> inference supervisor (single-use, no launchd at login)
          -> pinned guardian
            -> pinned llama-server (offline, private socket, per-run key)
```

The controller owns conversation state. The provider receives an immutable
snapshot and a deadline. The supervisor owns process lifecycle. The app never
executes a shell or chooses an arbitrary model path.

## Personal mode and iMessage mode

| Property | Personal mode | iMessage mode |
| --- | --- | --- |
| Input | Typed in the AEGIS window | Dedicated account message |
| Account | Primary macOS account | Secondary account |
| Messages access | None | Read and send after approval |
| Authorization | Explicit opt-in per launch | Sender, chat and replay policy |
| Reply path | Direct to the window | Through the Messages bridge |
| Replay ledger | Session-local only | Shared production ledger |
| Start | Manual button | Manual pilot start |
| Risk | Local model resource use | External message delivery |

The two modes share the inference boundary. They do not share authorization.

## Opt-in lifecycle

1. App starts with personal inference disabled. No model process exists.
2. The user opens Settings and selects "Enable local inference (experimental)".
3. The app runs read-only checks: runner pin, disk digest, free memory, no
   existing worker, no arbitrary path.
4. The user selects Start. The supervisor starts once and reports READY.
5. Each question gets one bounded request. The UI shows phase and total time.
6. Stop cancels the request, waits for cleanup and verifies no worker remains.
7. Quit stops the supervisor and shows an explicit stopped state.

Any failed check disables Start and shows the exact failed category. There is no
automatic retry.

## Containment

- Fixed runner path from a reviewed version directory.
- Strict CDHash and whole-file digest check before exec.
- Clean working directory. Only `HOME` and a fixed `PATH` in the child
  environment.
- Reject `GGML_BACKEND_PATH`, loader overrides and non-system libraries.
- Private Unix socket with mode `0600` and a per-run key on stdin.
- One worker slot. No parallel generations.
- No network listener. The runner gets `--offline`.
- Process group verification and teardown by group.
- Maximum prompt and reply byte limits. Maximum context exchanges.
- No file, calendar, reminder or message tool is reachable from a prompt.

## Budgets

Keep the tested limits. Start conservative.

| Phase | Limit | Evidence |
| --- | ---: | --- |
| Admission and authentication | 3 s | Existing pilot budget |
| Cold startup | 25 s | 13.43 s measured, 1.5x plus margin |
| One generation | 5 s | 689 ms slowest measured completion |
| Cleanup | 8 s | Existing tested allowance |
| Response | 2 s | Existing allowance |
| Caller deadline | 45 s | Sum plus 2 s margin |

The 25 s startup and 5 s generation figures come from the Phase 2.3 20B
benchmark. They are conservative for a smaller model and unverified for any new
model. Measure again before changing them.

## Failure handling

| Failure | Behavior |
| --- | --- |
| Runner pin or digest mismatch | Refuse before exec. Show `runner_pin`. |
| Memory pressure critical or unknown | Refuse before exec. Show `pressure`. |
| Startup timeout | Kill the group, confirm cleanup, show `startup`. |
| Cancellation | Kill the group, commit nothing, show `cancelled`. |
| Generation timeout | Kill the group, commit nothing, show `timeout`. |
| Invalid or oversized reply | Reject, commit nothing, show `response`. |
| Cleanup failure | Mark the supervisor unusable, show `recovery_required`. |
| Second concurrent ask | Refuse with `busy`. Do not queue. |

A failed request never commits a user turn. The next ask may start only after
cleanup is confirmed.

## Memory and privacy

The personal mode starts with conversation memory only. It does not read
Messages, contacts, calendars or files. It does not persist facts across
launches. Reset clears the context and the displayed history. Future durable
memory needs the separate design in
[MEMORY_AND_CAPABILITIES.md](MEMORY_AND_CAPABILITIES.md).

## Manual verification for a future approved test

Do this only with separate approval and a new signed stage.

1. Verify the stage and all signatures. Confirm no job is registered.
2. Confirm memory pressure is 1 or 2 and no worker exists.
3. Start the app with personal mode enabled by hand. Do not add a login item.
4. Confirm READY, one process group, the pinned runner and one socket.
5. Ask one short synthetic question. Confirm one answer and measured phases.
6. Ask one follow-up. Confirm the bounded context.
7. Select Stop during a request. Confirm cancellation and no worker remains.
8. Reset and confirm an empty history.
9. Quit. Confirm no supervisor, guardian, worker, socket or runtime directory.
10. Preserve the log and record the exact versions and hashes.

## Resource estimates

Measured on the Phase 2.3 20B run: 13,430 ms cold readiness, 534-689 ms per
completion and a 258.8 MiB runner process footprint high-water mark. The model
file is 13.8 GB on disk. These values are measurements for that model only.

Unverified estimates for a future smaller model: 2-8 GB disk, 1-4 GB memory and
1-3 s warm replies. Treat these as estimates. Measure before any claim.

## Remaining approvals

- A new signed personal-mode stage.
- Explicit approval to execute the model.
- Loaded-image and no-IP-socket verification for the new run.
- A fresh memory-pressure reading.
- A new manual no-send verification procedure.
- Separate review before any durable memory or personal integration.
