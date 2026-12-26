#!/bin/bash
set -euo pipefail
umask 022

root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
out="${BRIDGE_BUILD_DIR:-$root/.build/management-bridge}"
app="$out/AEGIS Management Bridge.app"

if [ ! -d "$app" ]; then
    echo "Build the app first: $root/native/management-bridge/build.sh" >&2
    exit 1
fi
codesign --verify --deep --strict "$app"

stage=$(mktemp -d /Users/Shared/AEGIS-management-bridge.XXXXXXXX)
cp -R "$app" "$stage/AEGIS Management Bridge.app"
# The stage is private to UID 501 and group staff (which includes UID 502).
chgrp -R staff "$stage"
chmod 750 "$stage"
chmod -R go-w,o-rwx "$stage/AEGIS Management Bridge.app"
cat > "$stage/START-HERE.txt" <<'TXT'
AEGIS Management Bridge - Phase 2.7
===================================

This folder holds one signed native app with two roles.
Role selection uses the logged-in operating-system account.

A. In AEGISaegis (UID 502):
   1. Double-click "AEGIS Management Bridge.app".
   2. Confirm the window says "Bridge Agent - UID 502" and "LISTENING".
   3. The agent creates ~/Library/AEGIS Management Bridge with mode 0700.
      If startup fails, the window shows the cause and its path.
   4. Leave the app running. Closing its window keeps the agent alive.

B. In exampleuser (UID 501):
   1. Double-click the same "AEGIS Management Bridge.app".
   2. The manager window opens. A connected green heartbeat confirms the
      authenticated UID 501 -> UID 502 bridge.
   3. Use Diagnostics to run approved checks. Service controls stay locked.

The app uses local Unix-domain IPC only. It has no external network listener.
It does not use ~/Library/Application Support.
No login startup is registered. No live AEGIS service is started or stopped.
TXT
chgrp staff "$stage/START-HERE.txt"
chmod 640 "$stage/START-HERE.txt"
codesign --verify --deep --strict "$stage/AEGIS Management Bridge.app"
if [ "$(stat -f '%Sg' "$stage")" != "staff" ]; then
    echo "Stage group is not staff" >&2
    exit 1
fi

printf 'Staged app: %s\n' "$stage/AEGIS Management Bridge.app"
printf 'Instructions: %s\n' "$stage/START-HERE.txt"
codesign -dv --verbose=4 "$stage/AEGIS Management Bridge.app" 2>&1 | grep -E '^(Identifier|CDHash|Signature)='
