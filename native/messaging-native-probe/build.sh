#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
src="$root/native/messaging-native-probe"
mkdir -p "$root/.build/messaging-native-probe"
dir=$(mktemp -d "$root/.build/messaging-native-probe/build.XXXXXXXX")
app="$dir/AEGIS Messaging Access Probe.app"
mkdir -p "$app/Contents/MacOS"
swiftc -swift-version 5 "$src/ProbeCore.swift" "$src/ProbeTests.swift" -lsqlite3 -o "$dir/probe-tests"
"$dir/probe-tests"
swiftc -swift-version 5 "$src/ProbeCore.swift" "$src/ProbeApp.swift" -framework AppKit -lsqlite3 -o "$app/Contents/MacOS/AEGISMessagingProbe"
cp "$src/Info.plist" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
codesign -dr - "$app" 2>&1
