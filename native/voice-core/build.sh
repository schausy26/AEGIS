#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD/../../.build"
out="$root/voice-core"
mkdir -p "$root/mod" "$out"

swiftc -module-cache-path "$root/mod" Core.swift Assistant.swift Speech.swift Tests.swift -o "$root/voice-core-tests"
"$root/voice-core-tests"

swiftc -module-cache-path "$root/mod" Core.swift Assistant.swift Speech.swift Main.swift -o "$out/aegis-voice-core"
echo "Built $out/aegis-voice-core"
