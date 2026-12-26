#!/bin/sh
# Compile and run the offline Phase 5.3 client-pin manifest helper.
# It writes only the paths named by the operator and never changes keychain,
# trust, ACLs, LaunchAgents or installed applications.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
root=$(CDPATH= cd -- "$q/../../../.." && pwd)
source="$q/ClientPinManifestTool.swift"
build="$root/.build/client-pin-manifest-tool"
binary="$build/client-pin-manifest-tool"
hash=$(/usr/bin/shasum -a 256 "$source" | /usr/bin/cut -d' ' -f1)
if [ ! -x "$binary" ] || [ "$(cat "$build/stamp" 2>/dev/null || true)" != "$hash" ]; then
    /bin/mkdir -p "$build"
    tmp="$binary.tmp.$$"
    /usr/bin/xcrun swiftc -swift-version 5 -O "$source" -framework CryptoKit -o "$tmp"
    /bin/mv "$tmp" "$binary"
    printf '%s' "$hash" > "$build/stamp"
fi
exec "$binary" "$@"
