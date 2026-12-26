#!/bin/sh
# Build and run the Phase 3.3/3.4 extended synthetic qualification harness.
# Synthetic fixtures only. Inference is opt-in for this harness and uses only
# the fixed numeric loopback endpoint. No production activation, Messages
# access, enrollment or send.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
native=$(dirname "$(dirname "$q")")
root=$(CDPATH= cd -- "$native/../.." && pwd)
build="$root/.build/crimson-extended-qualification"
/bin/mkdir -p "$build"
sources="$native/MessagePolicy.swift $native/ProtectedState.swift $native/ReplayLedger.swift \
$q/../SyntheticConversationContext.swift $q/../SyntheticReplayFixture.swift \
$q/../SyntheticMessagingRoute.swift $q/ConversationProviders.swift \
$q/AssistantCapabilities.swift $q/CrimsonLookup.swift $q/CrimsonSnapshot.swift $q/CrimsonRuntimeResources.swift \
$q/CrimsonNaturalLanguage.swift $q/CrimsonConversationFixtures.swift \
$q/LocalInference.swift $q/CrimsonLocalInterpreter.swift \
$q/CrimsonHybridPipeline.swift $q/CrimsonExtendedQualification.swift"
hash=$(/usr/bin/shasum -a 256 $sources | /usr/bin/shasum -a 256 | /usr/bin/cut -d' ' -f1)
binary="$build/crimson-extended-qualification"
stamp="$build/build.stamp"
if [ ! -x "$binary" ] || [ "$(cat "$stamp" 2>/dev/null || true)" != "$hash" ]; then
    export CLANG_MODULE_CACHE_PATH="$root/.build/modules"
    tmp="$binary.tmp.$$"
    /usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors -framework CryptoKit \
        $sources -lsqlite3 -o "$tmp"
    /bin/mv "$tmp" "$binary"
    printf '%s' "$hash" > "$stamp"
fi
exec "$binary" "$@"
