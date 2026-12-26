#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD/../../../.build"
stage=$(mktemp -d "${TMPDIR:-/tmp}/aegis-voice.XXXXXXXX")
app="$stage/AEGIS Voice.app"
mkdir -p "$app/Contents/MacOS" "$root/mod"
swiftc -module-cache-path "$root/mod" Routing.swift Page.swift Bridge.swift Tests.swift -o "$root/voice-tests"
"$root/voice-tests"
swiftc -module-cache-path "$root/mod" Routing.swift Page.swift Bridge.swift Voice.swift -o "$app/Contents/MacOS/Voice"
cp Info.plist "$app/Contents/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
out="$root/AEGIS Voice.app"
mkdir -p "$out"
ditto --noextattr "$app/Contents" "$out/Contents"
codesign --verify "$out"
echo "Built $out"
