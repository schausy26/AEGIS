#!/bin/sh
set -eu
umask 077
fixtures=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
native=$(dirname "$fixtures")
root=$(CDPATH= cd -- "$native/../.." && pwd)
mkdir -p "$root/.build/synthetic-ai-messaging"
run_dir=$(mktemp -d "$root/.build/synthetic-ai-messaging/test.XXXXXXXX")
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors \
    "$native/MessagePolicy.swift" "$native/ProtectedState.swift" "$native/ReplayLedger.swift" \
    "$fixtures/SyntheticConversationContext.swift" "$fixtures/SyntheticReplayFixture.swift" "$fixtures/SyntheticMessagingRoute.swift" "$fixtures/SyntheticMessagingTests.swift" \
    -lsqlite3 -o "$run_dir/synthetic-messaging-tests"
"$run_dir/synthetic-messaging-tests"
