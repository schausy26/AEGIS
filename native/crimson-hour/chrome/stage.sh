#!/bin/sh
# Stage only. Does not register a host, install an extension or start Chrome.
set -eu
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
out="$here/../../../.build/crimson-reader"
mkdir -p "$out"
cp "$here/manifest.json" "$here/worker.mjs" "$here/capture.mjs" "$here/../dashboard.mjs" "$here/../sessions.mjs" "$out/"
