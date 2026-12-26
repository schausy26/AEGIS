#!/bin/sh
set -eu
umask 077
root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
src="$root/native/messaging-native"
mkdir -p "$root/.build/native-fixed-ping"
build_dir=$(mktemp -d "$root/.build/native-fixed-ping/build.XXXXXXXX")
app="$build_dir/AEGIS Fixed Ping.app"

run_test() {
    name="$1"
    shift
    /usr/bin/xcrun swiftc -swift-version 5 "$@" "$src/$name.swift" -lsqlite3 -o "$build_dir/$name"
    "$build_dir/$name"
}

set -- "$src/MessagePolicy.swift" "$src/MessageReader.swift" "$src/ReplayLedger.swift" \
    "$src/ProtectedState.swift" "$src/ListenerCore.swift"
run_test FixedPingTests "$@" "$src/OwnedChild.swift" "$src/FixedReply.swift" "$src/Preflight.swift"
run_test MessagePolicyTests "$src/MessagePolicy.swift"
run_test MessageReaderTests "$src/MessagePolicy.swift" "$src/MessageReader.swift"
run_test ReplayLedgerTests "$src/ReplayLedger.swift"
run_test ProtectedStateTests "$src/ReplayLedger.swift" "$src/ProtectedState.swift"
run_test ListenerCoreTests "$@"

mkdir -m 755 "$app" "$app/Contents" "$app/Contents/MacOS"
/usr/bin/xcrun swiftc -swift-version 5 -O "$@" "$src/OwnedChild.swift" "$src/FixedReply.swift" \
    "$src/Preflight.swift" "$src/MessagingApp.swift" -framework AppKit -lsqlite3 \
    -o "$app/Contents/MacOS/AEGISMessaging"
chmod 755 "$app/Contents/MacOS/AEGISMessaging"
/usr/bin/install -m 644 "$src/Info.plist" "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
# Sign in the private build directory before any staging or cross-account access.
(umask 022; /usr/bin/codesign --sign - "$app")
/usr/bin/codesign --verify --strict "$app"
printf 'Signed app: %s\n' "$app"
/usr/bin/codesign -dv --verbose=4 "$app" 2>&1 | /usr/bin/grep -E '^(Identifier|CDHash|Signature)='
