# Phase 2.2 authenticated cross-account fixture

- Branch `codex/authenticated-ai-messaging`
- Phase 2.1 base `a28fbf4e1782559dca028770e586525c4d8cc36d`
- Tested implementation `ebdb0a8f587d39e3e38b16250ea63cdc30c6aa3a`
- Unchanged transport, audit-token verifier, and v2 codec imported at `550369c1ef8a9eb9019cc413fe94cc0efaecc74e`

## Boundary and permissions

Both executables check real and effective UID. Each connection checks the
kernel peer UID and validates the running peer against its exact CDHash using
the socket's audit token and Security.framework. The signed client embeds the
server pin. The UID 501 operator supplies the staged client pin to the server
from the trusted build receipt. Authentication precedes application frame I/O.
The fixtures reuse the v2 codec and echo its request ID for positive mock replies.

The stage is owned by UID 501 with mode `0700`. Its one non-inheriting ACL
entry gives UID 502 directory search. The `0700` server grants UID 502
`read,readextattr` for dynamic code verification. The `0700` client and
unpinned control grant UID 502 `read,execute,readextattr`. The server creates
a `0600` socket and gives UID 502 socket write permission for connect.
Matching UID and code identity are still required. UID 502 checks effective
filesystem access during its suite. There are no ACLs on production paths.

The Phase 2.1 router runs on the client with a temporary protected ledger and
an in-memory fake sender. Its monotonic request deadline reaches the IPC
adapter. The server uses the same deterministic mock. The concurrent case
holds one authenticated ASK while an overlapping connection receives a
fixed busy refusal. During this hold, the client verifies that a synthetic
PING still receives one fake reply and a competing local ASK is dropped.
No live sender or model code is linked. Diagnostics contain fixed stages,
categories, and numeric Security.framework status values.

## Verified runs

- Signed UID 501-to-501 suite passed reciprocal identity, request/response and
  ID correlation, wrong expected UID and CDHash, separate same-UID unpinned
  executable rejection, malformed frame, input and response deadlines,
  disconnect, overlapping connections, continued fixture PING, fake reply
  count, and durable replay checks.
- Normal and injected-failure paths removed the exact socket. The local
  suite also verified temporary replay cleanup and removed its own stage.
- The UID 501 side of the cross-account run rejected an actual UID 501
  connection on the UID 502 endpoint and reached `READY`. An attempt to
  execute the UID 502 client as UID 501 returned `WRONG_LOCAL_UID`.
  Owner, POSIX modes, and exact non-inheriting stage, binary, and socket ACLs
  were inspected in that run. The positive UID 502 exchange is pending.
  The waiting server reached its 120-second deadline, removed its socket,
  and exited. A fresh UID 501 start is required for the manual run.
- Phase 2.1's six fixture suites, the frontend build, and 19 offline Cargo
  tests passed. The frontend reported its existing chunk-size warning.
- The installed Fixed Ping signature and CDHash matched, and UID 502's
  PID 70802 remained running. The real inference executable and its pin were
  outside the fixture.

Repeat the complete local signed suite with:

```sh
native/messaging-native/synthetic-ai/ipc/test.sh
```

## Complete the UID 502 run

Staged directory `/Users/Shared/AEGIS-phase22.ZCoRAOKA`

| Executable | CDHash |
| --- | --- |
| server | `882eba6601a3d0abb05db053306ccc6a88aab35f` |
| client | `d9d42a9acee5a0a524d964e43297bbf996977137` |
| unpinned-client | `6c87661901a345ef8497c53191425610c4ec241a` |

Use a new Terminal on each account. Start the exact disposable peer under
the personal account (UID 501).

```sh
/Users/Shared/AEGIS-phase22.ZCoRAOKA/server d9d42a9acee5a0a524d964e43297bbf996977137
```

Once it prints `stage=listen result=READY`, run this in AEGISaegis (UID 502)
within the 120-second server window.

```sh
/Users/Shared/AEGIS-phase22.ZCoRAOKA/client
```

Require `stage=client_suite result=PASS`, `stage=server_suite result=PASS`,
and their cleanup statuses.
Keep only the `phase22` categories and fixed numeric diagnostics if reporting
a failure. The unrelated Fixed Ping listener can stay running on both
success and failure. A duplicate start on this fixture path refuses a
preexisting socket. Start a fresh stage if a forcible termination leaves a
socket of uncertain ownership.

## Limitations

This is a bounded, scripted fixture. The concurrent case verifies the
second-request refusal while the first response is held. A production accept
loop and inference process supervision remain separate. Socket I/O is
deadline-bounded. The synchronous Security.framework identity call itself
has no separate watchdog in this fixture. A hard process kill can bypass
userspace socket cleanup. The current llama-server CDHash mismatch and real
model activation remain separate Phase 2.3 approval gates.
