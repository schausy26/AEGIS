#!/bin/sh
set -eu

fixtures=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
synthetic=$(dirname "$fixtures")
native=$(dirname "$synthetic")
root=$(CDPATH= cd -- "$native/../.." && pwd)
case "$#" in
    1) ;;
    *) printf '%s\n' 'Use --same-uid or --cross-account.' >&2; exit 2 ;;
esac
[ "$(/usr/bin/id -u)" = 501 ]
case "$1" in
    --same-uid)
        cross=false
        uid=501
        ;;
    --cross-account)
        [ "$(/usr/bin/id -u AEGISaegis)" = 502 ]
        cross=true
        uid=502
        ;;
    *) printf '%s\n' 'Use --same-uid or --cross-account.' >&2; exit 2 ;;
esac

umask 077
mkdir -p "$root/.build/synthetic-ai-messaging"
build=$(/usr/bin/mktemp -d "$root/.build/synthetic-ai-messaging/ipc-build.XXXXXXXX")
stage=$(/usr/bin/mktemp -d /Users/Shared/AEGIS-phase22.XXXXXXXX)
# Materialize the unchanged transport, identity and wire codec at a pinned
# repository revision. The other checkout can stay unopened.
transport=550369c1ef8a9eb9019cc413fe94cc0efaecc74e
for file in AuthenticatedTransport PeerIdentity RequestCorrelation ChatProtocol; do
    git -C "$root" show "$transport:native/ai-ipc/$file.swift" > "$build/$file.swift"
done

compile() {
    /usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors -D AEGIS_AUTH_FIXTURE "$@" \
        "$build/AuthenticatedTransport.swift" "$build/PeerIdentity.swift" \
        "$build/RequestCorrelation.swift" "$build/ChatProtocol.swift" \
        "$native/MessagePolicy.swift" "$native/ProtectedState.swift" "$native/ReplayLedger.swift" \
        "$synthetic/SyntheticConversationContext.swift" "$synthetic/SyntheticReplayFixture.swift" "$synthetic/SyntheticMessagingRoute.swift" \
        "$fixtures/FixtureWire.swift" "$fixtures/ContextWire.swift" -framework Security -lsqlite3
}

config() {
    cat <<SWIFT
enum FixtureConfig {
    static let stage = "$stage"
    static let socket = stage + "/probe.sock"
    static let serverUID: UInt32 = 501
    static let clientUID: UInt32 = $uid
    static let crossAccount = $cross
    static let serverPin = "$1"
}
SWIFT
}

sign() {
    /usr/bin/codesign --force --sign - --identifier "com.aegis.phase22.$1" "$2"
    /usr/bin/codesign --verify --strict "$2"
}

hash() {
    /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'
}

config "" > "$build/ServerConfig.swift"
compile "$build/ServerConfig.swift" "$fixtures/FixtureServer.swift" -o "$stage/server"
sign server "$stage/server"
server_pin=$(hash "$stage/server")
[ "${#server_pin}" = 40 ]
config "$server_pin" > "$build/ClientConfig.swift"
compile "$build/ClientConfig.swift" "$fixtures/FixtureClient.swift" -o "$stage/client"
sign client "$stage/client"
client_pin=$(hash "$stage/client")
[ "${#client_pin}" = 40 ] && [ "$server_pin" != "$client_pin" ]

/bin/cp "$stage/client" "$stage/unpinned-client"
sign unpinned "$stage/unpinned-client"
unpinned=$(hash "$stage/unpinned-client")
[ "${#unpinned}" = 40 ] && [ "$unpinned" != "$client_pin" ]
/bin/chmod 700 "$stage/server" "$stage/client" "$stage/unpinned-client"
if [ "$cross" = true ]; then
    /bin/chmod +a 'user:AEGISaegis allow search' "$stage"
    /bin/chmod +a 'user:AEGISaegis allow read,readextattr' "$stage/server"
    /bin/chmod +a 'user:AEGISaegis allow read,execute,readextattr' "$stage/client" "$stage/unpinned-client"
fi
/usr/bin/codesign --verify --strict "$stage/server"
/usr/bin/codesign --verify --strict "$stage/client"
/usr/bin/codesign --verify --strict "$stage/unpinned-client"
[ "$(hash "$stage/server")" = "$server_pin" ]
[ "$(hash "$stage/client")" = "$client_pin" ]
[ "$(hash "$stage/unpinned-client")" = "$unpinned" ]
printf 'PHASE22_STAGE=%s\nSERVER_CDHASH=%s\nCLIENT_CDHASH=%s\nUNPINNED_CDHASH=%s\n' \
    "$stage" "$server_pin" "$client_pin" "$unpinned"
