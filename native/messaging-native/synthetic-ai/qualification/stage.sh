#!/bin/sh
set -eu
qual=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
synthetic=$(dirname "$qual")
native=$(dirname "$synthetic")
root=$(CDPATH= cd -- "$native/../.." && pwd)
[ "$#" = 1 ] && [ "$(/usr/bin/id -u)" = 501 ]
pilot=false
prefix=phase23
case "$1" in
    --mock)
        define=AEGIS_MODEL_FIXTURE
        client_uid=501
        cross=false
        ;;
    --real-candidate|--conversation-candidate)
        define=AEGIS_QUALIFICATION_REAL
        client_uid=502
        cross=true
        [ "$(/usr/bin/id -u AEGISaegis)" = 502 ]
        [ "$(/usr/bin/uname -m)" = arm64 ]
        if [ "$1" = --conversation-candidate ]; then
            pilot=true
            prefix=phase25
        fi
        ;;
    *) printf '%s\n' 'Use --mock, --real-candidate, or --conversation-candidate.' >&2; exit 2 ;;
esac

signing_identity=${AEGIS_SIGN_IDENTITY:-}
signing_fingerprint=${AEGIS_SIGN_FINGERPRINT:-}
signing_fingerprint_lower=
signing_mode=adhoc
if [ -n "$signing_identity" ]; then
    signing_mode=identity
    printf '%s\n' "$signing_fingerprint" | \
        /usr/bin/grep -E '^[0-9A-Fa-f]{40}$' >/dev/null || {
        printf '%s\n' 'REFUSED: identity signing requires a 40-hex AEGIS_SIGN_FINGERPRINT' >&2
        exit 2
    }
    signing_fingerprint=$(printf '%s' "$signing_fingerprint" | /usr/bin/tr 'a-f' 'A-F')
    signing_fingerprint_lower=$(printf '%s' "$signing_fingerprint" | /usr/bin/tr 'A-F' 'a-f')
    matches=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null | \
        /usr/bin/grep -F "$signing_fingerprint \"$signing_identity\"" | \
        /usr/bin/wc -l | /usr/bin/tr -d ' ')
    if [ "$matches" != 1 ]; then
        printf 'REFUSED: signing identity does not match fingerprint: %s\n' "$signing_identity" >&2
        exit 2
    fi
elif [ -n "$signing_fingerprint" ]; then
    printf '%s\n' 'REFUSED: AEGIS_SIGN_FINGERPRINT requires AEGIS_SIGN_IDENTITY' >&2
    exit 2
fi
if [ -n "${AEGIS_APP_IDENTIFIER:-}" ]; then
    case "$AEGIS_APP_IDENTIFIER" in
        *[!A-Za-z0-9.-]*|'')
            printf '%s\n' 'REFUSED: AEGIS_APP_IDENTIFIER must use letters, digits, dots or hyphens' >&2
            exit 2
            ;;
    esac
fi

client_pin_public_key=${AEGIS_CLIENT_PIN_PUBLIC_KEY:-}
if [ -n "$client_pin_public_key" ]; then
    printf '%s\n' "$client_pin_public_key" | \
        /usr/bin/grep -E '^[A-Za-z0-9+/]{43}=$' >/dev/null || {
        printf '%s\n' 'REFUSED: AEGIS_CLIENT_PIN_PUBLIC_KEY must be base64 for a 32-byte Ed25519 public key' >&2
        exit 2
    }
fi

umask 077
mkdir -p "$root/.build/gpt-oss-qualification"
build=$(/usr/bin/mktemp -d "$root/.build/gpt-oss-qualification/build.XXXXXXXX")
stage=$(/usr/bin/mktemp -d "/Users/Shared/AEGIS-$prefix.XXXXXXXX")
/usr/bin/python3 "$qual/export_sources.py" "$root" "$build"
cat > "$build/ServicePinKey.swift" <<SWIFT
enum ServicePinKey {
    static let publicKeyBase64 = "$client_pin_public_key"
}
SWIFT
/usr/bin/xcrun clang -Wall -Wextra -Werror -c "$qual/ModelSample.c" -o "$build/ModelSample.o"
/usr/bin/xcrun clang -Wall -Wextra -Werror -c "$qual/ServiceManagementAcl.c" -o "$build/ServiceManagementAcl.o"

sign_as() {
    if [ "$signing_mode" = identity ]; then
        requirement="=designated => identifier \"$1\" and certificate root = H\"$signing_fingerprint_lower\""
        /usr/bin/codesign --force --sign "$signing_identity" --identifier "$1" \
            --requirements "$requirement" "$2"
    else
        /usr/bin/codesign --force --sign - --identifier "$1" "$2"
    fi
    /usr/bin/codesign --verify --strict "$2"
    if [ "$signing_mode" = identity ]; then
        /usr/bin/codesign --verify --strict \
            -R "=identifier \"$1\" and certificate root = H\"$signing_fingerprint_lower\"" "$2"
    fi
}

sign() {
    sign_as "com.aegis.$prefix.$1" "$2"
}

app_identifier=${AEGIS_APP_IDENTIFIER:-com.aegis.$prefix.pilot.${stage##*.}}

hash() {
    /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'
}

fixture_pin=
if [ "$cross" = false ]; then
    /usr/bin/xcrun swiftc -swift-version 5 "$build/AuthenticatedTransport.swift" "$build/PeerIdentity.swift" \
        "$build/SyntheticModelFixture.swift" -framework Security -o "$stage/model-fixture"
    sign model-fixture "$stage/model-fixture"
    fixture_pin=$(hash "$stage/model-fixture")
fi
/usr/bin/xcrun swiftc -swift-version 5 -D "$define" "$build/OwnedChild.swift" "$build/ModelGuardian.swift" \
    "$build/PeerIdentity.swift" "$build/AuthenticatedTransport.swift" "$qual/RunnerQualification.swift" \
    -framework Security -o "$stage/guardian"
sign guardian "$stage/guardian"
guardian_pin=$(hash "$stage/guardian")

cat > "$build/GuardianPin.swift" <<SWIFT
enum GuardianPin {
    static let path = "$stage/guardian"
    static let hash = "$guardian_pin"
    static let fixtureHash = "$fixture_pin"
}
SWIFT

config() {
    cat <<SWIFT
enum FixtureConfig {
    static let stage = "$stage"
    static let socket = stage + "/ipc.sock"
    static let activation = stage + "/supervision/activate.sock"
    static let serverUID: UInt32 = 501
    static let clientUID: UInt32 = $client_uid
    static let crossAccount = $cross
    static let serverPin = "$1"
    static let control = "AEGIS synthetic qualification batch"
}
SWIFT
}

common() {
    /usr/bin/xcrun swiftc -swift-version 5 -D "$define" "$@" \
        "$build/AuthenticatedTransport.swift" "$build/PeerIdentity.swift" \
        "$build/RequestCorrelation.swift" "$build/ChatProtocol.swift" "$qual/QualificationMetrics.swift" \
        "$build/ModelSample.o" -framework Security -lsqlite3
}

compile_server_side() {
    common "$@" "$qual/RunnerQualification.swift" "$build/GuardianPin.swift" \
        "$build/OwnedChild.swift" "$build/VerifiedPeerProcess.swift" "$build/VerifiedLocalInference.swift" \
        "$build/RuntimeAdmission.swift" "$build/ConversationMemory.swift" "$build/LocalInference.swift" -lbsm
}

config "" > "$build/ServerConfig.swift"
if [ "$pilot" = true ]; then
    compile_server_side -D AEGIS_EXPERIMENTAL_CHAT -D AEGIS_CONVERSATION_PILOT \
        "$build/ServerConfig.swift" "$build/ReviewJobActivation.swift" "$synthetic/SyntheticConversationContext.swift" \
        "$synthetic/ipc/FixtureWire.swift" "$synthetic/ipc/ContextWire.swift" "$qual/PilotBackend.swift" -o "$stage/server"
else
    compile_server_side "$build/ServerConfig.swift" "$build/ReviewJobActivation.swift" \
        "$synthetic/ipc/FixtureWire.swift" "$qual/QualificationServer.swift" -o "$stage/server"
fi
sign server "$stage/server"
server_pin=$(hash "$stage/server")
config "$server_pin" > "$build/ClientConfig.swift"
if [ "$pilot" = true ]; then
    app="$stage/AEGIS Conversation Pilot.app"
    executable="$app/Contents/MacOS/AEGISMessaging"
    /bin/mkdir -p "$app/Contents/MacOS"
    /usr/bin/python3 - "$native" "$build" "$app" "$app_identifier" <<'PY'
from pathlib import Path
import plistlib
import sys

native, build, app = map(Path, sys.argv[1:4])
old = "AND m.text = 'AEGIS PING' COLLATE BINARY"
new = """AND length(CAST(m.text AS BLOB)) BETWEEN 1 AND 1024"""
reader = (native / "MessageReader.swift").read_text()
if reader.count(old) != 1:
    raise SystemExit("Reviewed fixed-ping reader no longer matches the isolated pilot transform")
(build / "PilotMessageReader.swift").write_text(reader.replace(old, new))
with (native / "Info.plist").open("rb") as file:
    info = plistlib.load(file)
info.update(CFBundleIdentifier=sys.argv[4],
            CFBundleName="AEGIS Conversation Pilot", CFBundleDisplayName="AEGIS Conversation Pilot",
            NSAppleEventsUsageDescription="Check Messages permissions and submit an authorized reply in the opt-in local conversation pilot.")
with (app / "Contents/Info.plist").open("xb") as file:
    plistlib.dump(info, file)
PY
    /bin/mkdir -m 755 "$app/Contents/Resources" "$app/Contents/Resources/crimson-hour"
    for module in bridge.mjs dashboard.mjs fixture.mjs sessions.mjs snapshot.mjs; do
        /usr/bin/install -m 644 "$root/native/crimson-hour/$module" \
            "$app/Contents/Resources/crimson-hour/$module"
    done
    common -D AEGIS_AUTH_FIXTURE "$build/ClientConfig.swift" "$synthetic/ipc/FixtureWire.swift" \
        "$synthetic/ipc/ContextWire.swift" "$native/MessagePolicy.swift" "$native/ReplayLedger.swift" \
        "$native/ProtectedState.swift" "$native/ListenerCore.swift" "$build/PilotMessageReader.swift" \
        "$native/Preflight.swift" "$native/FixedReply.swift" "$native/OwnedChild.swift" \
        "$synthetic/SyntheticConversationContext.swift" "$synthetic/SyntheticReplayFixture.swift" \
        "$synthetic/SyntheticMessagingRoute.swift" \
        "$qual/CrimsonLookup.swift" "$qual/CrimsonNaturalLanguage.swift" \
        "$qual/CrimsonSnapshot.swift" "$qual/CrimsonRuntimeResources.swift" \
        "$qual/ServiceCore.swift" "$qual/PilotCrimson.swift" \
        "$qual/ServiceLifecycle.swift" "$qual/ServiceManagement.swift" \
        "$qual/ServiceAgent.swift" "$build/ServicePinKey.swift" \
        "$qual/ServiceCoreTests.swift" "$qual/ServiceLifecycleTests.swift" \
        "$qual/CrimsonCandidateTests.swift" \
        "$qual/PilotApp.swift" "$build/ServiceManagementAcl.o" \
        -framework AppKit -framework CryptoKit -o "$executable"
    /bin/chmod 755 "$app" "$app/Contents" "$app/Contents/MacOS" \
        "$app/Contents/Resources" "$app/Contents/Resources/crimson-hour" "$executable"
    /bin/chmod 644 "$app/Contents/Info.plist" "$app/Contents/Resources/crimson-hour/"*.mjs
    (umask 022; sign_as "$app_identifier" "$app")
    /usr/bin/codesign --verify --deep --strict "$app"
    (cd / && "$executable" --candidate-selftest)
    client_path="$app"
else
    common -D AEGIS_AUTH_FIXTURE "$build/ClientConfig.swift" "$synthetic/ipc/FixtureWire.swift" \
        "$native/MessagePolicy.swift" "$native/ReplayLedger.swift" "$native/ProtectedState.swift" \
        "$synthetic/SyntheticConversationContext.swift" "$synthetic/SyntheticReplayFixture.swift" "$synthetic/SyntheticMessagingRoute.swift" \
        "$qual/QualificationClient.swift" -o "$stage/client"
    sign client "$stage/client"
    /bin/chmod 700 "$stage/client"
    client_path="$stage/client"
fi
client_pin=$(hash "$client_path")
/bin/chmod 700 "$stage/server" "$stage/guardian"

if [ "$cross" = true ]; then
    "$stage/server" --check-runner
    if [ "$pilot" = true ]; then
        /bin/chmod +a 'user:AEGISaegis allow list,search' "$stage"
    else
        /bin/chmod +a 'user:AEGISaegis allow search' "$stage"
        /bin/chmod +a 'user:AEGISaegis allow read,execute,readextattr' "$stage/client"
    fi
    /bin/chmod +a 'user:AEGISaegis allow read,readextattr' "$stage/server"
    mkdir -m 700 "$stage/supervision"
    /usr/bin/python3 - "$stage" "$client_pin" "$pilot" <<'PY'
import pathlib
import plistlib
import sys

stage = pathlib.Path(sys.argv[1])
supervision = stage / "supervision"
log = supervision / "qualification.log"
log.touch(mode=0o600, exist_ok=False)
pilot = sys.argv[3] == "true"
label = ("com.aegis.phase25." if pilot else "com.aegis.phase23.") + stage.name.split(".")[-1]
job = {
    "Label": label,
    "ProgramArguments": [str(stage / "server"),
                         "--approved-conversation" if pilot else "--approved-real-inference", sys.argv[2]],
    "RunAtLoad": False,
    "LaunchOnlyOnce": True,
    "KeepAlive": False,
    "AbandonProcessGroup": False,
    "StandardOutPath": str(log),
    "StandardErrorPath": str(log),
    "Sockets": {
        "Phase23Containment": {
            "SockPathName": str(supervision / "activate.sock"),
            "SockPathMode": 0o600,
            "SockType": "stream",
            "Passive": True,
        },
    },
}
with (supervision / (label + ".plist")).open("xb") as f:
    plistlib.dump(job, f)
print("JOB_LABEL=" + label)
PY
    /usr/bin/plutil -lint "$stage/supervision/"*.plist
else
    compile_server_side -D AEGIS_EXPERIMENTAL_CHAT -D AEGIS_CONVERSATION_PILOT \
        "$build/ServerConfig.swift" "$build/ReviewJobActivation.swift" "$synthetic/SyntheticConversationContext.swift" \
        "$synthetic/ipc/FixtureWire.swift" "$synthetic/ipc/ContextWire.swift" "$qual/PilotBackend.swift" \
        "$native/MessagePolicy.swift" "$native/ProtectedState.swift" "$native/ReplayLedger.swift" \
        "$synthetic/SyntheticReplayFixture.swift" "$synthetic/SyntheticMessagingRoute.swift" \
        "$qual/PilotPipelineTests.swift" -o "$build/PilotPipelineTests"
    sign PilotPipelineTests "$build/PilotPipelineTests"
    printf 'PIPELINE_CDHASH=%s\n' "$(hash "$build/PilotPipelineTests")"
    for test in InferenceLifecycleTests InferenceFailureTests; do
        compile_server_side "$build/$test.swift" -o "$build/$test"
        sign "$test" "$build/$test"
    done
fi

/usr/bin/codesign --verify --strict "$stage/server"
/usr/bin/codesign --verify --strict "$client_path"
[ "$(hash "$stage/server")" = "$server_pin" ]
[ "$(hash "$client_path")" = "$client_pin" ]
designated_requirement=$(/usr/bin/codesign -d -r- "$client_path" 2>&1 | \
    /usr/bin/sed -n -e 's/^designated => //p' -e 's/^# designated => //p')
if [ -n "$client_pin_public_key" ]; then pin_configured=yes; else pin_configured=no; fi
printf 'QUALIFICATION_STAGE=%s\nQUALIFICATION_BUILD=%s\nSERVER_CDHASH=%s\nCLIENT_CDHASH=%s\nGUARDIAN_CDHASH=%s\nAPP_IDENTIFIER=%s\nSIGNING_MODE=%s\nSIGNING_FINGERPRINT=%s\nDESIGNATED_REQUIREMENT=%s\nCLIENT_PIN_KEY_CONFIGURED=%s\n' \
    "$stage" "$build" "$server_pin" "$client_pin" "$guardian_pin" "$app_identifier" "$signing_mode" "$signing_fingerprint" "$designated_requirement" "$pin_configured"
