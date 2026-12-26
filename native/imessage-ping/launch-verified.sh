#!/bin/sh
set -eu

fail() {
    printf '%s\n' "AEGIS integrity check failed. Startup refused." >&2
    exit 1
}

[ "$(/usr/bin/id -un)" = "AEGISaegis" ] || fail

RUNTIME="/Users/AEGISaegis/Library/AEGIS Ping Runtime"
UID_NOW=$(/usr/bin/id -u)

[ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || fail
[ "$(/usr/bin/stat -f '%u:%Lp' "$RUNTIME")" = "$UID_NOW:700" ] || fail

verify() {
    [ -f "$1" ] && [ ! -L "$1" ] || fail
    [ "$(/usr/bin/stat -f '%u:%Lp:%l' "$1")" = "$UID_NOW:600:1" ] || fail
    actual=$(/usr/bin/shasum -a 256 < "$1")
    [ "${actual%% *}" = "$2" ] || fail
}

verify "$RUNTIME/bridge.py" \
"f2a3c18cc54fdc976d9c3bd1b491f83afb854c9f5cd79c4fcebfa4a6cd6ff693"

verify "$RUNTIME/reply.applescript" \
"9e096d6b2a590cd809b39b99572f837200f14c587c78f9c123e83514b595ffc5"

printf '%s\n' "AEGIS runtime integrity verified."
exec /usr/bin/python3 -I "$RUNTIME/bridge.py" --configured
