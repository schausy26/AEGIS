#!/bin/bash
set -eu
cd "$(dirname "$0")"
out=../../.build
mkdir -p "$out"
clang -Wall -Werror test.c -o "$out/test-status"
"$out/test-status"
clang -Wall -Werror -c bridge.c -o "$out/status.o"
bundle="$out/AEGIS Account Status.app"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AccountStatus</string>
<key>CFBundleIdentifier</key><string>com.aegis.account-status</string>
<key>CFBundleName</key><string>AEGIS Account Status</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
swiftc -swift-version 6 -module-cache-path "$out/swift-cache" -import-objc-header bridge.h main.swift "$out/status.o" -o "$bundle/Contents/MacOS/AccountStatus"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
