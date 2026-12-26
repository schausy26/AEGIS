# Phase 5 — permanent service architecture

Status: implemented and tested offline only. The Crimson kill switch remains
active, all live listeners are stopped, and no live Messages, Crimson Hub,
permission, keychain, install, deployment or TCC change was made.

Base checkpoint: `a3714a7` on `feat/crimson-imessage-lookup`.

## Architecture before and after

Before Phase 5:

```
PilotApp timer -> CheckedMessageSource -> SyntheticMessagingRoute
    -> PilotCrimson (single hard-coded capability)
        -> CrimsonResponder -> CrimsonLookup -> bundled bridge.mjs
        -> snapshot.mjs validates v1 document; undated PROVIDER_UNAVAILABLE
           never expired; no provider boundary, scheduler or shared health/log
```

After Phase 5:

```
PilotApp timer -> CheckedMessageSource -> SyntheticMessagingRoute
    -> ServiceRouter -> AssistantProvider protocol -> PilotCrimson
        -> ServiceCapabilities / ServiceRuntimeConfiguration / ServiceHealth
        -> CrimsonResponder -> CrimsonLookup -> pinned bridge.mjs
        -> snapshot.mjs (lifecycle policy, expiry, scheduler, backoff,
           last-known-good status)
    -> PilotMessagingTransport (reply transport adapter)
    -> ServiceLogger (fixed allowlisted structured records)

Operator side: provider.mjs (read-only observation boundary, no network or
credentials) -> snapshot-export.mjs (atomic validated publication)
```

The existing iMessage route, sender authorization, replay ledger, single-flight
execution, message and reply limits, protected input check, AppleScript reply
helper, default-off flags, kill switch and cross-account snapshot checks are
preserved. Fixed Ping is unchanged.

## Workstream 1 — stable application identity

Investigation on this host (updated by the follow-up stable-signing
qualification in `STABLE_SIGNING.md`):

- The operator created one valid local identity, `354594A91293C355EEBAE71032F06735805C34D4 "AEGIS Development"`. The earlier Phase 5 host check found 0 valid identities. See `STABLE_SIGNING.md` for the qualified candidate pair and installation procedure.
- The current ad hoc candidate requirement is `cdhash H"<exact hash>"`.
  Rebuilding any byte, changing the Info.plist or bundle identifier, or
  re-signing ad hoc changes the CDHash. macOS privacy grants (Full Disk Access
  and Automation) are tied to the exact app path and code requirement, so each
  ad hoc replacement no longer matches the previous grant and needs a fresh
  grant. Changing the random bundle identifier at the same time also changes
  the app identity.
- No paid service is needed. A locally created self-signed code-signing
  certificate in the login keychain gives a stable designated requirement based
  on the identifier and certificate leaf. Rebuilds signed with the same
  certificate keep that requirement, so an existing TCC grant can remain valid.
  This was not created or tested because it changes the user's keychain.

Implemented in `stage.sh`:

- `AEGIS_SIGN_IDENTITY="<certificate common name>"` signs with a persistent
  local identity instead of `-` (ad hoc). It now requires
  `AEGIS_SIGN_FINGERPRINT="<40 hex SHA-1>"`. The script checks the exact
  fingerprint and name pair in the codesigning identity list before building
  and sets the designated requirement to `identifier "<identifier>" and
  certificate root = H"<sha1>"`. The receipt reports `SIGNING_MODE=identity` or
  `SIGNING_MODE=adhoc`, plus `SIGNING_FINGERPRINT` and
  `DESIGNATED_REQUIREMENT`.
- `AEGIS_APP_IDENTIFIER="<fixed bundle and signing identifier>"` fixes the app
  bundle and signing identifier for an update. Invalid characters are refused
  before building. The selected permanent identifier is
  `com.aegis.conversation.service`; see `STABLE_SIGNING.md`.
- Ad hoc signing remains the default. With neither signing variable set,
  behavior is unchanged.

Manual certificate setup (one time, operator only; not run in this phase):

1. Open Keychain Access, then Certificate Assistant > Create a Certificate.
2. Name it for example `AEGIS Local Code Signing`, choose Identity Type
   "Self Signed Root" and Certificate Type "Code Signing", and store it in the
   login keychain.
3. Mark the certificate trusted for Code Signing (Always Trust).
4. Build with both stable options, for example:

   ```sh
   AEGIS_SIGN_IDENTITY='AEGIS Development' \
   AEGIS_SIGN_FINGERPRINT='354594A91293C355EEBAE71032F06735805C34D4' \
   AEGIS_APP_IDENTIFIER='com.aegis.conversation.service' \
   sh native/messaging-native/synthetic-ai/qualification/stage.sh --conversation-candidate
   ```

5. Install the first copy at its permanent path as UID 502 and grant Full Disk
   Access and Automation once. Verify the requirement with
   `codesign -d -r-`. Later updates must use the same certificate, identifier
   and installed path. Do not edit the TCC database, disable SIP or revoke
   existing permissions.

## Workstream 2 — unified service architecture

Implemented in `ServiceCore.swift` and wired into `PilotCrimson` / `PilotApp`:

- **Capability registry:** each capability has an identifier, read-only flag,
  implementation status, authorization description, its own enable variable
  and its own kill-switch path. `crimson.snapshot` keeps
  `AEGIS_CRIMSON_SNAPSHOT` and `crimson-snapshot.disabled`;
  `local.inference` is registered as unimplemented with an independent planned
  switch and always reports `unimplemented`, never `enabled`. One capability
  switch does not enable or disable another.
- **Runtime configuration:** exact flag value `1`; default off; unknown switch
  state fails closed.
- **Provider interface and router:** `AssistantProvider` and `ServiceRouter`
  select the first admitting provider. Structured refusal wording still falls
  through the first registered provider, preserving existing behavior.
- **Authorization and conversation state:** existing route sender checks and
  bounded conversation state remain authoritative; no duplicate policy exists.
- **Transport adapter:** `PilotMessagingTransport` implements
  `MessagingTransportAdapter` for protected input verification and bounded
  reply submission.
- **Structured logging:** `ServiceLogger` emits only fixed allowlisted tokens;
  request text, paths, raw errors and oversized values are rejected.
- **Service health:** `ServiceHealth` is the single owner of capability state
  and reports disabled-by-default, kill-switch-active, kill-switch-unavailable,
  unimplemented and enabled states. `PilotCrimson.health` is computed live, so
  a kill switch created after startup changes health immediately. Admission and
  reply use the same health value.

## Workstream 3 — automatic Crimson retrieval boundary

Implemented in `native/crimson-hour/provider.mjs` (offline, operator side):

- Converts one bounded observation into the same validated v1 snapshot document
  and rejects credential-shaped fields (`cookie`, `authorization`, `header`,
  `password`, `token`, `credential`, `secret`, `mfa`, `session`, `profile`,
  URL/path fields) at the top level and inside session rows. It rejects any
  unknown session field and emits only the validated normalized rows, so no
  unvalidated extra field can reach a published snapshot. It performs no
  network request and reads no browser state.
- Distinguishes `UNAUTHENTICATED`, `UNAVAILABLE`, `STALE`, `EMPTY` and
  `POPULATED`. Unauthenticated becomes `AUTHENTICATION_REQUIRED`; unavailable
  becomes `PROVIDER_UNAVAILABLE`; empty requires a confirmed empty dashboard;
  populated requires at least one row; a stale observation is refused so it is
  never republished as current.
- Every converted state carries `observedAt`.
- `readProviderObservation` accepts an injected read-only callback;
  `createMockPortalProvider` is an offline fixture provider for tests. A future
  live adapter must supply an operator-authenticated observation through that
  boundary and must not extract cookies, passwords or MFA secrets.
- No live portal request or browser automation exists.

## Workstream 4 — snapshot lifecycle

Implemented in `native/crimson-hour/snapshot.mjs`,
`snapshot-export.mjs`, `CrimsonSnapshot.swift` and `CrimsonLookup.swift`:

- **Observation times for all states:** `AUTHENTICATION_REQUIRED` and
  `PROVIDER_UNAVAILABLE` accept and carry `observedAt`. `snapshot-export.mjs`
  stamps it automatically when omitted. Phase 4 undated documents still parse,
  but the JS bridge fails closed (`INVALID_DATA`) without a trusted time. The
  native reader substitutes the checked file modification time so legacy
  documents expire automatically instead of staying current forever.
- **Explicit expiration:** dated non-dashboard states return `STALE` with
  their observation time after the 5-minute policy instead of remaining
  available. Dashboard staleness remains the existing 5-minute policy.
- **Refresh scheduling and backoff (policy-only):** pure tested functions
  define the refresh interval (60 s), capped exponential failure backoff
  (30 s base, 5 min cap) and due checks. No timer, persistence or live
  scheduler is wired into the listener or provider.
- **Last-known-good:** `lastKnownGoodStatus` reports `CURRENT`, `STALE` or
  `NONE` with the observation time; stale data is never treated as current.
- **Atomic publication and validation:** `snapshot-export.mjs` already writes a
  temporary `0600` file with the UID 502 read ACL, fsyncs and renames atomically.
  All provider output passes the pinned `snapshot.mjs` validation.
- **Ownership and cross-account checks:** existing UID 501 owner, no
  group/world write, single link, bounded size, safe parent directory,
  no-symlink open and changed-during-read checks remain unchanged.
- **Pinned module update:** `snapshot.mjs` SHA-256 pin updated in
  `CrimsonRuntimeResources.swift`; the bundle still contains the five pinned
  modules.

## Changed files

- `native/crimson-hour/snapshot.mjs`
- `native/crimson-hour/snapshot-export.mjs`
- `native/crimson-hour/provider.mjs` (new)
- `native/crimson-hour/test/snapshot.test.mjs`
- `native/crimson-hour/test/snapshot-export.test.mjs`
- `native/crimson-hour/test/provider.test.mjs` (new)
- `native/crimson-hour/README.md`
- `native/messaging-native/synthetic-ai/qualification/ServiceCore.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/ServiceCoreTests.swift` (new)
- `native/messaging-native/synthetic-ai/qualification/PilotCrimson.swift`
- `native/messaging-native/synthetic-ai/qualification/PilotApp.swift`
- `native/messaging-native/synthetic-ai/qualification/CrimsonSnapshot.swift`
- `native/messaging-native/synthetic-ai/qualification/CrimsonLookup.swift`
- `native/messaging-native/synthetic-ai/qualification/CrimsonRuntimeResources.swift`
- `native/messaging-native/synthetic-ai/qualification/CrimsonSnapshotTests.swift`
- `native/messaging-native/synthetic-ai/qualification/crimson-snapshot-tests.sh`
- `native/messaging-native/synthetic-ai/qualification/stage.sh`
- `ARCHITECTURE.md`, `README.md`
- `native/messaging-native/synthetic-ai/qualification/PHASE_4_0C.md`
- this file

## Test commands and results

| Command | Result |
| --- | --- |
| `node --test native/crimson-hour/test/*.test.mjs` | 38 passed, 0 failed (adds provider boundary including nested row rejection, bridge-level undated fail-closed, expiry and scheduler checks). |
| `sh native/messaging-native/synthetic-ai/qualification/crimson-snapshot-tests.sh` | 78 PASS lines; includes legacy/dated expiry checks and 21 service-core checks. |
| `sh .../pilot-offline.sh --console-tests` | Exit 0; console 18/18, route suites 10/10; final `PARTIAL` is expected for this partial mode. |
| `sh .../crimson-extended-qualification.sh --offline --runs 1` | 243 cases; reply/intent/date/teacher 1.0; fallback 9/9. |
| `sh .../stage.sh --conversation-candidate` | Exit 0; 68 candidate PASS lines including `phase40b stage=candidate_selftest result=PASS` and service-core checks; ad hoc signing default verified. |
| `AEGIS_SIGN_IDENTITY='No Such Identity' sh .../stage.sh --conversation-candidate` | Exit 2 before build: `REFUSED: signing identity not found`. |
| `AEGIS_APP_IDENTIFIER='bad id' sh .../stage.sh --conversation-candidate` | Exit 2 before build: refused invalid identifier characters. |

Final staged candidate for this phase: `/Users/Shared/AEGIS-phase25.c3phvcRg/AEGIS Conversation Pilot.app`, identifier `com.aegis.phase25.pilot.c3phvcRg`, ad hoc CDHash `e66bf7b423513b6423274cc3057cf2cacd52d677`. It is staging evidence only and was not installed or launched.

The follow-up stable-signing qualification tested the signing-with-identity
path with the local `AEGIS Development` certificate and permanent identifier
`com.aegis.conversation.service`. Two candidates passed self-test, signature,
requirement, certificate and resource checks with different CDHashes and the
same stable requirement. See `STABLE_SIGNING.md` for the results and the
supervised installation procedure.

## Security review findings

- No new network, browser, credential, model, permission, install, launchd or
  live-message path was added.
- Existing sender authorization, replay ledger, single-flight, deadline,
  uncertain-delivery and kill-switch checks are unchanged.
- `PilotCrimson` still fails closed when disabled, killed or unreadable.
- Legacy undated states now expire using the checked file modification time;
  file ownership and path checks still run before the metadata is used.
- Provider input rejects credential-shaped and unknown fields before
  validation; a stale observation is refused.
- Structured logs cannot contain request text, paths or raw errors.
- Stable signing reduces repeated permission disruption but requires protecting
  the login keychain private key; a self-signed certificate does not provide
  third-party identity attestation or notarization.
- `snapshot.mjs` changed and its pin matches the tracked file and staged
  bundle.
- Provider output is validated and normalized; nested credential or extra row
  fields are refused.
- Direct JS evaluation of a legacy undated state fails closed; only the native
  reader supplies the checked file time for expiry.
- Stable signing preflight refuses unknown identities and invalid identifiers.

## Implemented and tested vs. policy-only vs. deferred

- **Implemented and wired in the listener:** service core capabilities, health,
  logging, router, transport adapter, live kill switch and provider integration.
- **Implemented and tested offline:** snapshot all-state observation times,
  dated and legacy expiry, provider observation boundary, normalized
  publication, stable-signing options and their preflight checks.
- **Policy-only / not wired:** refresh scheduler, backoff state machine and
  last-known-good helpers are tested library functions; there is no scheduler
  loop or persistence in the listener.
- **Deferred:** live authenticated Crimson Hub adapter, background refresh,
  permanent install and launchd registration, and live supervised verification.

## Remaining blockers and next manual actions

- The local signing certificate exists and is qualified offline. The operator
  must approve installation, the one-time UID 502 permission grants, the
  permission-persistence test and a reviewed launchd job; none were performed
  in the qualification.
- A permanent UID 502 install path, a reviewed launchd job, one-time Full Disk
  Access and Automation grants, and supervised live verification remain
  uninstalled and unverified.
- A live authenticated Crimson Hub adapter is not implemented; the provider
  boundary is documented and tested only with offline fixtures.
- The refresh scheduler is a pure policy module; no daemon or timer is enabled.
- Recommended next phase: supervised deployment of the fixed-identity service
  with a reviewed launchd job, followed by a manual-session portal capture
  adapter behind the new provider boundary.
