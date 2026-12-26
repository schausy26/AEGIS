#!/bin/bash
set -euo pipefail
umask 022

root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
src="$root/native/management-bridge"
out="${BRIDGE_BUILD_DIR:-$root/.build/management-bridge}"
render_preview=0
if [ "${1:-}" = "--preview" ]; then
    render_preview=1
elif [ "$#" -gt 0 ]; then
    echo "Usage: $0 [--preview]" >&2
    exit 2
fi

mkdir -p "$out"
module_cache="$out/swift-module-cache"
mkdir -p "$module_cache"

core=(
    "$src/AuthenticatedTransport.swift"
    "$src/PeerIdentity.swift"
    "$src/BridgeIdentity.swift"
    "$src/BridgeProtocol.swift"
    "$src/BridgeStateStore.swift"
    "$src/BridgeServices.swift"
    "$src/BridgeDiagnostics.swift"
    "$src/BridgeAgentServer.swift"
    "$src/BridgeClient.swift"
    "$src/BridgeManagerSession.swift"
    "$src/BridgeManagerViewModel.swift"
    "$src/LoginStartup.swift"
)

clang -Wall -Wextra -Werror -c "$src/bridge_acl.c" -o "$out/bridge_acl.o"

# Tests use one signing identifier. The probe is a copy with a different
# identifier and CDHash, so the real Unix-socket authentication path can reject it.
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors \
    -module-cache-path "$module_cache" \
    -import-objc-header "$src/bridge_acl.h" \
    "${core[@]}" "$src/BridgeTests.swift" "$out/bridge_acl.o" \
    -framework Security -framework AppKit -lsqlite3 \
    -o "$out/bridge-tests"
codesign --force --sign - --identifier com.aegis.management-bridge.tests "$out/bridge-tests"
codesign --verify --strict "$out/bridge-tests"
cp "$out/bridge-tests" "$out/bridge-probe"
codesign --force --sign - --identifier com.aegis.management-bridge.probe "$out/bridge-probe"
codesign --verify --strict "$out/bridge-probe"
"$out/bridge-tests" --probe-path "$out/bridge-probe" | tee "$out/bridge-tests.log"

app="$out/AEGIS Management Bridge.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$src/Info.plist" "$app/Contents/Info.plist"
chmod 644 "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors \
    -module-cache-path "$module_cache" \
    -import-objc-header "$src/bridge_acl.h" \
    "${core[@]}" \
    "$src/BridgeTheme.swift" "$src/BridgeViews.swift" "$src/BridgePreview.swift" \
    "$src/BridgeApp.swift" "$src/main.swift" \
    "$out/bridge_acl.o" \
    -framework Security -framework AppKit -framework SwiftUI -lsqlite3 \
    -o "$app/Contents/MacOS/AEGISManagementBridge"
chmod 755 "$app/Contents/MacOS/AEGISManagementBridge"
codesign --force --sign - --identifier com.aegis.management-bridge "$app"
codesign --verify --deep --strict "$app"

plan_plist="$out/startup-plan.plist"
"$app/Contents/MacOS/AEGISManagementBridge" --print-startup-plan > "$plan_plist"
plutil -lint "$plan_plist"
rm -f "$plan_plist"

if [ "$render_preview" -eq 1 ]; then
    rm -rf "$out/preview"
    "$app/Contents/MacOS/AEGISManagementBridge" --render-preview "$out/preview"
fi

printf 'Signed app: %s\n' "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep -E '^(Identifier|CDHash|Signature)='
printf 'Test log: %s\n' "$out/bridge-tests.log"
