#!/bin/sh
# Build and run the Phase 4.0A offline provider and deployment boundary tests.
# Temporary local files only. No portal, browser, Messages, credential,
# network, model, permission change or deployment.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
native=$(dirname "$(dirname "$q")")
root=$(CDPATH= cd -- "$native/../.." && pwd)
build="$root/.build/crimson-snapshot-tests"
/bin/mkdir -p "$build"
sources="$q/../SyntheticConversationContext.swift $q/CrimsonLookup.swift \
$q/CrimsonNaturalLanguage.swift $q/CrimsonSnapshot.swift \
$q/CrimsonRuntimeResources.swift $q/ServiceCore.swift $q/PilotCrimson.swift \
$q/ServiceLifecycle.swift $q/ServiceManagement.swift \
$q/ServiceCoreTests.swift $q/ServiceLifecycleTests.swift $q/CrimsonSnapshotTests.swift"
acl_source="$q/ServiceManagementAcl.c"
hash=$(/usr/bin/shasum -a 256 $sources "$acl_source" | /usr/bin/shasum -a 256 | /usr/bin/cut -d' ' -f1)
binary="$build/crimson-snapshot-tests"
stamp="$build/build.stamp"
if [ ! -x "$binary" ] || [ "$(cat "$stamp" 2>/dev/null || true)" != "$hash" ]; then
    export CLANG_MODULE_CACHE_PATH="$root/.build/modules"
    tmp="$binary.tmp.$$"
    acl_object="$build/ServiceManagementAcl.o"
    /usr/bin/xcrun clang -Wall -Wextra -Werror -c "$acl_source" -o "$acl_object"
    /usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors -framework CryptoKit \
        -framework Security $sources "$acl_object" -o "$tmp"
    /bin/mv "$tmp" "$binary"
    printf '%s' "$hash" > "$stamp"
fi
exec "$binary" "$@"
