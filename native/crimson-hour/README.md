# Crimson Hour offline typed lookup

Status: offline, synthetic only. This folder supports the developer console's
`AEGIS ASK CRIMSON <date>` path with fictional fixtures and fake delivery. It
does not read the real Crimson Hour portal, the Messages database, student
records, credentials, cookies or browser state. It does not enroll, write,
send a live message, call a model or run a browser. Live use is not authorized.

## Provenance

`sessions.mjs` and `dashboard.mjs` are byte-identical copies of the verified
read-only prototype modules from `/Users/exampleuser/Projects/AEGIS/aegis-crimson-hour`
on branch `codex/crimson-hour-readonly` at commit
`f5e28eb368fe7cd78001aa379400680c174590de`.

| File | SHA-256 |
| --- | --- |
| `sessions.mjs` | `622709bb7770da8796734f2d3e2eaec09417b9451db309aaad21a29e69276225` |
| `dashboard.mjs` | `5e7aa75b317adc0101cc338c4bd61cf93526bb63b0bb371e3c4e3b26e2ed98ae` |

`readDashboard` is preserved in `dashboard.mjs` for a future supervised DOM
check. This folder does not import the original live adapter, browser driver or
confirmation executor. `confirmation.mjs` remains a reference for future
enrollment planning only.

## Offline request format

The existing console `AEGIS ASK ` entry point passes the prompt to the
reusable `CrimsonResponder` before the generic fixture or model provider.
Both the strict structured command and natural-language requests work here.

```text
AEGIS ASK CRIMSON 2026-12-08
AEGIS ASK CRIMSON 2026-12-08 teacher=Grace
AEGIS ASK CRIMSON 2026-12-08 title=Math Help
AEGIS ASK CRIMSON 2026-12-08 teacher=Grace title=Math Help
AEGIS ASK CRIMSON 2026-12-08 teacher=Grace page=2
```

- The first word is `CRIMSON` (case-insensitive). The second word is an exact
  ISO date (`YYYY-MM-DD`) valid for the Chicago calendar.
- Filters are `teacher=<text>` and `title=<text>`, case-insensitive literal
  substrings combined by AND. A filter value continues across spaces until the
  next recognized field (`teacher=`, `title=`, `page=`).
- `page=N` is an optional 1-based page from 1 to 999. The default is 1. One
  row is returned per reply so the 96 UTF-8 byte reply cap is deterministic.
  Repeat the same date and filters with the next `page=N` to see remaining
  rows.
- Duplicate, blank, unknown and malformed fields, an invalid date, a bare
  `CRIMSON`, or leftover text fail locally with no reply. A malformed or
  write-like request never reaches the provider or the bridge.

## Natural-language requests

The same AEGIS messaging route also admits recognized Crimson natural-language
messages. No `AEGIS`, `ASK` or `CRIMSON` prefix is required for those messages:
the route still checks sender authorization, replay admission, deadlines, input
limits and reply limits before any lookup. Other messages keep their existing
behavior and the generic provider still handles non-Crimson conversation.

Examples:

```text
Who has crimson hour tomorrow?
Does Ford have any spots left?
Show me Rider's crimson sessions.
Find me a quiet study hall.
Sign me up for Ford crimson hour.
What about Thursday?
The second one.
Never mind.
```

The deterministic parser in `CrimsonNaturalLanguage.swift` uses lowercasing,
punctuation stripping, common weekday, month and casual date spellings such as
`tmrw` and `2morrow`, honorifics such as `Mr` and `Ms`, and an injectable clock
with America/Chicago date resolution. It asks for clarification when one request
names two known teachers. `CrimsonLookup` structured commands still take
precedence. Bounded conversation context keeps the last date, teacher and title
filters, and it clears on reset, eviction, a non-Crimson turn or cancellation.
Bare follow-ups such as `how many spots`, `sign me up` and `sign me up for the
second one` reuse the current selection. Multiple matches ask for an ordinal
choice instead of silently picking a row. "The second one" uses the same query
and `page=N` path.

Enrollment wording is recognized and never falls through to the generic
provider. The response is a clearly simulated preview only, with `not enrolled`
and no submission, success claim or state change. Stale data and missing fields
show an explicit limitation instead of invented availability, rooms or
enrollment.

## Synthetic provider and states

`fixture.mjs` supplies clearly fictional dashboard-shaped input, an injected
observation time and a separate fixture clock. Each fixture keeps its source
date and original observation time. A request date never changes that time.
The fixture includes Grace Example, Math Help, room F12 and 7 open spots on
2026-12-08, another date, an explicitly empty confirmed date, and a long
Unicode row. Room is optional; absent room data displays `room unknown`. No
room is inferred from a name, and live room extraction is not claimed.

The verified `interpretDashboard`, `dashboardDate`, `validDate` and `lookup`
functions evaluate the fixture. Distinct outcomes are: open with count, open
with unknown count, explicit full, unavailable, unknown availability, no
match, confirmed empty date, date not displayed, sign-in required, stale data,
invalid/unrecognized data, conflicting availability (fails closed), bad,
impossible or future timestamps (fail closed) and provider unavailable. A
confirmed empty day stays confirmed empty when filters are applied. An
unobserved date is never treated as zero sessions. The Swift adapter also
checks that returned dates and pagination match the request.

## Bounded bridge

`bridge.mjs` is a fixed reviewed local module run by the vetted installed
`/usr/local/bin/node` executable. Swift passes one bounded JSON request over
stdin (16 KiB limit), clears the child environment, discards stderr, caps
stdout at 32 KiB, and terminates and reaps the child on timeout or bad output.
Requests may carry an optional bounded `titleAny` term list for natural-language
word search; the verified `lookup` still evaluates the selected sessions.
There is no shell, `eval`, request-supplied path, script text or dynamic
import. The Swift adapter rejects malformed JSON, unknown result kinds and
inconsistent rows, then formats one bounded line. Replies over 96 UTF-8 bytes
fall back to an explicit index/total message instead of claiming no matches.

`school.crimson.lookup` is registered as a read-only simulated capability.
`SIMULATE school.crimson.lookup` runs the typed lookup rather than returning
a static string.

## Tests and commands

```sh
q=native/messaging-native/synthetic-ai/qualification
node --test native/crimson-hour/test/*.test.mjs
sh "$q/pilot-offline.sh" --console-tests
printf '%s\n' 'AEGIS ASK CRIMSON 2026-12-08' \
  'AEGIS ASK CRIMSON 2026-12-08 teacher=Grace title=Math Help' \
  'REPLAY' 'QUIT' | sh "$q/pilot-console.sh"
```

Only synthetic tests in `native/crimson-hour/test` and the existing offline
console suites are used. The console uses a fixed synthetic fixture clock for
deterministic relative dates. No live network, browser, model, Messages
database or real delivery is used. The console-only run is partial evidence.

## Snapshot provider (Phase 4.0A/4.0B, offline only)

`snapshot.mjs` defines the versioned, bounded snapshot contract for a future
read-only provider. `bridge.mjs --snapshot` accepts one validated document and
the listener's trusted clock, then reuses `interpretDashboard`, `normalizeSessions`
and `runLookup`. The native seam (`CrimsonSnapshot.swift`) checks file type,
owner, permissions, link count, size, directory safety and a rename during the
read. Snapshot replies say `CRIMSON snapshot`; fixture replies keep `sim CRIMSON`.
The provider is default off behind `AEGIS_CRIMSON_SNAPSHOT=1` with a kill-switch
file, rechecked for each message by the candidate listener. `CrimsonBridgePins`
pins every module, and the listener runs a private copy of the verified bytes.

Phase 5 adds lifecycle and provider support. `snapshot.mjs` now accepts an
observation time on `AUTHENTICATION_REQUIRED` and `PROVIDER_UNAVAILABLE`, and a
dated state expires to `STALE` after five minutes. Legacy undated documents
remain readable; the native reader substitutes the checked file modification
time so they expire automatically. Pure scheduler helpers define the refresh
interval, capped failure backoff and last-known-good `CURRENT`/`STALE` status.
`snapshot-export.mjs` stamps an observation time on every state. `provider.mjs`
is an offline read-only observation boundary that maps unauthenticated,
unavailable, stale, empty and populated provider states to validated snapshot
documents, rejects credential-shaped fields and never performs network or
browser access. See `native/messaging-native/synthetic-ai/qualification/PHASE_5.md`.

Phase 5.2 adds `scheduler.mjs`: a pure refresh scheduler around the existing
lifecycle policy. It reads mock or injected provider data through
`readProviderObservation`, refuses stale observations, records capped failure
backoff and last-known-good status, and passes the validated document to a
caller-owned publication callback. It starts no timer and uses no network,
browser, credential or live provider. See `PHASE_5_2.md`.

The proposed read-only snapshot path is
`/Users/Shared/AEGIS Crimson Snapshot/snapshot.json`, owned by UID 501, mode
`0600`, with a directory mode `0700` and one ACL entry `user:AEGISaegis allow
search`. The file carries one ACL entry `user:AEGISaegis allow read`. Other
local accounts have no access. `snapshot-export.mjs` converts one manually
supplied dashboard JSON object from stdin into a validated snapshot and writes
it atomically with that ACL:

```sh
node native/crimson-hour/snapshot-export.mjs --stdout < capture.json
node native/crimson-hour/snapshot-export.mjs < capture.json
```

`snapshot-export.mjs` refuses unknown keys at every level, including inside
session rows, and refuses a date label whose weekday does not match the
observation date. See `native/messaging-native/synthetic-ai/qualification/PHASE_4_0A.md`
for the contract, `PHASE_4_0B.md` for the candidate, and `PHASE_4_0C.md` for the
exact template, ACL preflight and copy-and-paste supervised runbook. Live portal
capture, browser automation, deployment and live Messages are not implemented
or authorized.

Changing `bridge.mjs`, `dashboard.mjs`, `fixture.mjs`, `sessions.mjs` or
`snapshot.mjs` also requires updating the pins in `CrimsonRuntimeResources.swift`;
the snapshot self-test fails when they differ.

## Future work (not implemented)

1. A supervised read-only portal check under a manually signed-in personal
   session can verify date, freshness, room extraction and availability without
   submitting. Browser state stays private to that account.
2. After separate approval, test one authorized text through the dedicated
   AEGISaegis UID 502 Messages account to the same typed lookup. Use the
   existing authenticated cross-account conventions for a future UID 501
   provider. Messages must not access a raw browser. Validate one reply, replay
   refusal and no model fallback. Fixed Ping currently handles only `AEGIS PING`.
3. Plan separate enrollment. Review `confirmation.mjs` as a synthetic
   reference. Require a verified stable portal session ID and a fresh exact
   date, teacher, title, room, time and availability preview. Bind a short-lived
   single-use confirmation to the authorized sender, conversation and
   selection. Recheck for changes and existing enrollment, consume approval
   durably, submit once, then verify the exact schedule entry. On uncertainty
   stop for manual reconciliation. No automatic retry or unattended enrollment.
   Writes are not implemented now.

## Phase 5.4A offline refresher

Run `node native/crimson-hour/live-provider.mjs --enable --offline-check`
from the repository root on the UID 501 development account. The CLI
uses a temporary directory and a mock login page. No browser is wired.
The injected adapter and asynchronous scheduler share the snapshot writer
with the manual exporter. The automatic loop requires a private enable
marker, stops on a disable marker or signal, and writes separate bounded
refresh status. See `../messaging-native/synthetic-ai/qualification/PHASE_5_4.md`
for the gate contract, test results and pending integration.

## Phase 5.4B Chrome reader candidate

Run `sh native/crimson-hour/chrome/stage.sh` from the root to copy the
extension and its existing pinned parser into `.build/crimson-reader`.
Staging does not install anything. Chrome's site permission covers the
district host. The code limits capture to the operator-selected top frame
on the exact dashboard URL. No cookie, history, storage or all-sites
permission is requested. Use a dedicated dashboard tab without unsaved work.
Clicking the extension starts a native port. Clicking again stops it.
The refresh loop reloads that tab and requires a new document before reading
listings. No form submissions, enrollment or automatic login are implemented.

The unregistered native host is `chrome-host.mjs`. A reviewed launcher must
pin AEGIS_CRIMSON_ORIGIN to the exact extension origin including trailing slash,
set AEGIS_CRIMSON_READER=1 and forward Chrome's origin argument. Registration
must restrict allowed_origins to that same origin. No launcher, registration,
operator marker, ACL or extension is installed. The existing directory,
UID, lock and switch gates apply. The helper sends only a request ID to Chrome.
The extension returns bounded observations for validation. Closure or
malformed framing stops the helper. A login redirect to a different site
is treated as unavailable. Sign in manually before trying again.
