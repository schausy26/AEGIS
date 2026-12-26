# Stable signing qualification

Status: implemented and tested offline only. No app was installed, no listener
was started, no keychain setting or trust setting was changed, no TCC database
was changed, and no Messages, Crimson Hub, enrollment or live portal access was
used. The Crimson kill switch remains active.

Base checkpoint: `d9217ff` on `feat/crimson-imessage-lookup`.

## Verified local signing identity

`security find-identity -v -p codesigning` reports exactly one valid identity:

```
354594A91293C355EEBAE71032F06735805C34D4 "AEGIS Development"
```

The certificate was verified by reading only public certificate metadata. The
private key was never exported, read or transferred. Signing used the normal
macOS code-signing API and did not show a keychain authorization prompt.

| Field | Value |
| --- | --- |
| Common name | `AEGIS Development` |
| SHA-1 fingerprint | `354594A91293C355EEBAE71032F06735805C34D4` |
| SHA-256 fingerprint | `15A8F21427A8BFD2F2330866411CC96A53F97AB623D3B81AD5864A2C173F5083` |
| Subject and issuer | `/CN=AEGIS Development/O=AEGIS /OU=Engineering/C=US` (self-signed root) |
| Validity | Dec 16 2026 21:20:58 GMT to Dec 15 2031 21:20:58 GMT |
| Keychain | Login keychain of UID 501 |

The certificate has one user trust setting under UID 501: Code Signing policy,
`kSecTrustSettingsResultTrustRoot`, allowing the expired-certificate error.
System and admin trust settings contain no `AEGIS Development` entry. No trust
setting was modified.

## Signing implementation

`stage.sh` now enforces the exact identity fingerprint when identity signing is
selected:

- `AEGIS_SIGN_IDENTITY="<common name>"` selects identity signing.
- `AEGIS_SIGN_FINGERPRINT="<40 hex SHA-1>"` is required with identity signing.
  The script normalizes the value, checks that the exact fingerprint and name
  pair appears once in `security find-identity -v -p codesigning`, and refuses
  missing, malformed or mismatched fingerprints with exit code 2 before
  building. A fingerprint without an identity is also refused.
- Identity signing sets the designated requirement explicitly to
  `identifier "<identifier>" and certificate root = H"<sha1>"`. The script
  verifies the signature against that requirement after every signing step.
- The stage receipt now includes `SIGNING_FINGERPRINT` and
  `DESIGNATED_REQUIREMENT`.
- Ad hoc signing remains the default when neither variable is set, and the
  existing ad hoc behavior is unchanged.
- `AEGIS_APP_IDENTIFIER` remains optional and sets both the bundle identifier
  and the signing identifier.

## Permanent listener identity

Selected permanent bundle and signing identifier:
`com.aegis.conversation.service`.

The stable designated requirement, shared by every build with the same
identity and identifier, is:

```
identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"
```

This requirement does not include a CDHash. A rebuild with the same identity
and identifier keeps the requirement even when its CDHash changes.

Exact executable pins are preserved. `PeerIdentity` and `BridgeIdentity` still
compare the exact CDHash of the peer, and the candidate still embeds exact
server, guardian and model-runner pins. Stable app signing does not replace
those IPC or integrity pins with certificate trust.

## Qualified candidate pair

`stable-signing-qualification.sh` built two independent candidates with
`AEGIS_SIGN_IDENTITY='AEGIS Development'`,
`AEGIS_SIGN_FINGERPRINT='354594A91293C355EEBAE71032F06735805C34D4'` and
`AEGIS_APP_IDENTIFIER='com.aegis.conversation.service'`.

| Item | Candidate 1 | Candidate 2 |
| --- | --- | --- |
| Stage | `/Users/Shared/AEGIS-phase25.rZqGtDO6` | `/Users/Shared/AEGIS-phase25.OmHm64l5` |
| App | `/Users/Shared/AEGIS-phase25.rZqGtDO6/AEGIS Conversation Pilot.app` | `/Users/Shared/AEGIS-phase25.OmHm64l5/AEGIS Conversation Pilot.app` |
| Bundle identifier | `com.aegis.conversation.service` | `com.aegis.conversation.service` |
| App CDHash | `edec539fcf9ce89f011108fec17a65ab45b650e3` | `b2e15753706e34e5613adf14114fa51c968641ec` |
| Server CDHash | `cd998290770ce24eef72c61e684da5996c397900` | `0aee88dba13dcda8aa3453c65900b23c259c232d` |
| Guardian CDHash | `e8d0fc0eb2ed37f3fff9ea3a0f520b7147e5b70c` | `e8d0fc0eb2ed37f3fff9ea3a0f520b7147e5b70c` |
| Candidate self-test | PASS, 68 PASS lines | PASS, 68 PASS lines |

Both apps have the same designated requirement:

```
identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"
```

The app CDHashes differ (`edec539f...` and `b2e15753...`), and both satisfy the
same stable requirement. Server and guardian binaries also carry the same
self-signed certificate root requirement under their own identifiers. The
guardian binary is identical in both builds, so its CDHash is equal; the apps
and servers differ.

Qualification logs and extracted public certificates are under
`.build/stable-signing.P0FnYLAr/`.

## Verification results

The qualification script verified each app, server and guardian binary:

- `codesign --verify --strict` and `codesign --verify --deep --strict` for the
  apps, and strict verification for server and guardian binaries.
- Explicit evaluation of the same stable requirement on both candidates.
- Each embedded certificate fingerprint matches
  `354594A91293C355EEBAE71032F06735805C34D4`, the subject equals the issuer,
  and the certificate is not expired.
- `security verify-cert -p codeSign -L` succeeded with an empty `HOME`
  directory, which removes the UID 501 user trust settings from the check.
- Both candidates passed signature verification with that empty `HOME` and the
  exact stable requirement.
- App bundle identifiers, executable names, `_CodeSignature/CodeResources`, and
  the five bundled `crimson-hour` modules were checked. Each bundled module is
  byte-identical to the repository file and has mode `0644`.

A separate probe confirmed `SecStaticCodeCheckValidity` for the same
requirement with an empty `HOME`. Under the empty `HOME` simulation, no user
trust settings were present, and verification still succeeded because the
self-signed certificate is embedded in the signature and the requirement pins
the certificate root hash.

**Trust conclusion:** no additional public-certificate trust configuration is
needed for signature verification or designated-requirement evaluation under
UID 502. UID 502 does not need the private key or the login keychain. The
actual UID 502 session check is still a required manual step in the install
procedure below. Do not modify trust settings to make that step pass; stop and
report a failure instead. Gatekeeper distribution checks such as `spctl` are a
separate policy and were not tested or changed.

## Test commands and results

| Command | Result |
| --- | --- |
| `sh native/messaging-native/synthetic-ai/qualification/stable-signing-qualification.sh` | Exit 0; both candidates built, both self-tests PASS (68 PASS lines each), both apps have different CDHashes and the same stable requirement; resource and trust-simulation checks PASS. |
| `sh .../stage.sh --conversation-candidate` with `AEGIS_SIGN_IDENTITY` but no fingerprint | Exit 2 before build: `REFUSED: identity signing requires a 40-hex AEGIS_SIGN_FINGERPRINT`. |
| `sh .../stage.sh --conversation-candidate` with wrong fingerprint | Exit 2 before build: `REFUSED: signing identity does not match fingerprint: AEGIS Development`. |
| `node --test native/crimson-hour/test/*.test.mjs` | 38 passed, 0 failed. |
| `sh .../crimson-snapshot-tests.sh` | 78 PASS lines; `phase40a stage=self_test result=PASS`. |
| `sh .../pilot-offline.sh --console-tests` | Exit 0; final `PARTIAL` expected for partial offline mode. |
| `sh .../crimson-extended-qualification.sh --offline --runs 1` | Exit 0; 243 cases, reply/intent/date/teacher 1.0, fallback 9/9. |

## Supervised installation and permission-persistence procedure

This procedure is prepared but not executed. Each install, permission grant or
listener start needs explicit operator approval. Keep the Crimson kill switch
active and keep all live listeners stopped until a separate activation review.

1. **UID 501 preflight.** Run
   `sh native/messaging-native/synthetic-ai/qualification/stable-signing-qualification.sh`.
   Confirm the identity fingerprint and permanent identifier above, both
   candidate paths, both different CDHashes and the stable requirement. Confirm
   the Crimson kill switch is still present and no listener is running.
2. **UID 502 install at a permanent path.** In the `AEGISaegis` session, review
   the selected candidate path and copy it once to a fixed path, for example:

   ```sh
   /bin/mkdir -m 700 "$HOME/Applications"
   /usr/bin/ditto "/Users/Shared/AEGIS-phase25.rZqGtDO6/AEGIS Conversation Pilot.app" \
       "$HOME/Applications/AEGIS Conversation Service.app"
   ```

   Do not change the path after granting permissions. Verify ownership and
   reject group or other writes. If the copy is denied, stop; do not widen
   permissions.
3. **UID 502 signature check.** Verify the installed path with the exact stable
   requirement and record the observed identity, CDHash and designated
   requirement:

   ```sh
   app="$HOME/Applications/AEGIS Conversation Service.app"
   /usr/bin/codesign --verify --deep --strict \
     -R '=identifier "com.aegis.conversation.service" and certificate root = H"354594a91293c355eebae71032f06735805c34d4"' \
     "$app"
   /usr/bin/codesign -dvvv "$app" 2>&1 | /usr/bin/grep -E '^(Identifier|CDHash|Authority)='
   /usr/bin/codesign -d -r- "$app" 2>&1
   ```

   If verification fails, stop. Do not change trust settings, keychain access
   or TCC state.
4. **One-time permission grant.** In the `AEGISaegis` session, add the exact
   installed app path in System Settings > Privacy & Security > Full Disk
   Access. Launch the app in no-send preflight mode only, choose Run preflight,
   allow the Messages Automation prompt, and require the existing preflight
   checks to pass. Quit before any conversation mode starts. Do not edit the
   TCC database, reset permissions or revoke unrelated grants.
5. **Permission-persistence qualification.** With approval still limited to
   offline staging, build another candidate with the same identity, fingerprint
   and permanent identifier. Confirm its CDHash differs and its designated
   requirement is unchanged. Stop the app, replace only the installed app at
   the same fixed path with the new qualified candidate, repeat the exact
   signature check, and run no-send preflight again. The expected result is
   `PASS` with no new Full Disk Access or Automation grant prompt. If the
   prompt returns or preflight fails, stop and report; do not edit TCC.
6. **Listener activation remains separate.** A reviewed permanent launchd job
   and an explicit activation approval are still required. Keep the Crimson
   kill switch active and do not enable live Crimson or Messages delivery
   during this qualification.

## Update and rollback rules

- Always sign with the exact identity fingerprint, the permanent identifier
  `com.aegis.conversation.service`, and the pinned certificate root
  requirement. Reject any other identity or requirement.
- Keep the private key in the login keychain; never export it. Protect the
  keychain and plan certificate renewal before the 2031 expiry. A replacement
  certificate changes the requirement and needs a new permission grant.
- Keep every build's exact server, guardian, client and runner CDHash pins.
  Stable app signing is not a replacement for exact IPC authentication.
- Keep previous qualified candidates for rollback. Roll back by selecting a
  matching reviewed candidate at the same permanent path; never overwrite a
  candidate in place without recording its CDHash and requirement.
- The successful UID 502 session check, one-time grants, persistence test and
  launchd job remain unperformed and need operator approval.
