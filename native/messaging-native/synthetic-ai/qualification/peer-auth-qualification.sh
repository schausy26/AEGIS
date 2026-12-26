#!/bin/sh
# Phase 5.3 signed real-process peer authentication qualification.
# Builds disposable signed fixtures under .build and uses temporary Unix-domain
# sockets. It tests the production Swift ServiceManagementPeer path and the
# production Rust conversation_service peer verifier. No installed app, ACL,
# LaunchAgent, trust setting, keychain item or live service is changed.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
synthetic=$(dirname "$q")
native=$(dirname "$synthetic")
root=$(CDPATH= cd -- "$native/../.." && pwd)
umask 077
build=$(mktemp -d "$root/.build/peer-auth-qualification.XXXXXXXX")
sockdir=$(mktemp -d "/tmp/aegis-peer-auth.XXXXXXXX")
pids=""
cleanup() {
    for pid in $pids; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    rm -rf "$build" "$sockdir"
}
trap cleanup EXIT INT TERM

/usr/bin/xcrun clang -Wall -Wextra -Werror -c "$q/ServiceManagementAcl.c" -o "$build/acl.o"
export CLANG_MODULE_CACHE_PATH="$root/.build/modules"
/usr/bin/xcrun swiftc -swift-version 5 -framework CryptoKit -framework Security \
    "$synthetic/SyntheticConversationContext.swift" "$q/CrimsonLookup.swift" \
    "$q/CrimsonNaturalLanguage.swift" "$q/CrimsonSnapshot.swift" \
    "$q/CrimsonRuntimeResources.swift" "$q/ServiceCore.swift" "$q/PilotCrimson.swift" \
    "$q/ServiceLifecycle.swift" "$q/ServiceManagement.swift" \
    "$q/PeerAuthFixture.swift" "$build/acl.o" -o "$build/peer_auth_fixture"

for role in server client control; do
    cp "$build/peer_auth_fixture" "$build/peer_auth_$role"
    /usr/bin/codesign --force --sign - --identifier "com.aegis.qual.peer_auth_$role" \
        "$build/peer_auth_$role" >/dev/null 2>&1
    /usr/bin/codesign --verify --strict "$build/peer_auth_$role"
done
pin_server=$(/usr/bin/codesign -dv --verbose=4 "$build/peer_auth_server" 2>&1 | \
    /usr/bin/sed -n 's/^CDHash=//p')
pin_client=$(/usr/bin/codesign -dv --verbose=4 "$build/peer_auth_client" 2>&1 | \
    /usr/bin/sed -n 's/^CDHash=//p')
pin_control=$(/usr/bin/codesign -dv --verbose=4 "$build/peer_auth_control" 2>&1 | \
    /usr/bin/sed -n 's/^CDHash=//p')
[ -n "$pin_server" ] && [ -n "$pin_client" ] && [ -n "$pin_control" ]
[ "$pin_server" != "$pin_client" ] && [ "$pin_client" != "$pin_control" ] && \
    [ "$pin_server" != "$pin_control" ]
printf 'PEER_AUTH_SERVER_CDHASH=%s\nPEER_AUTH_CLIENT_CDHASH=%s\nPEER_AUTH_CONTROL_CDHASH=%s\n' \
    "$pin_server" "$pin_client" "$pin_control"

wait_ready() {
    log=$1
    n=0
    while [ "$n" -lt 100 ]; do
        if /usr/bin/grep -q '^FIXTURE_READY$' "$log" 2>/dev/null; then return 0; fi
        /bin/sleep 0.05
        n=$((n + 1))
    done
    printf 'FAIL: fixture did not become ready: %s\n' "$log" >&2
    return 1
}

failed=0
expect() {
    if ! /usr/bin/grep -q "$2" "$1"; then
        printf 'FAIL: expected %s in %s\n' "$2" "$1" >&2
        cat "$1" >&2
        failed=1
    fi
}
expect_absent() {
    if /usr/bin/grep -q "$2" "$1"; then
        printf 'FAIL: unexpected %s in %s\n' "$2" "$1" >&2
        cat "$1" >&2
        failed=1
    fi
}

# 1. Correct running peers verify each other over a temporary socket.
sock="$sockdir/positive.sock"
"$build/peer_auth_server" verify-server "$sock" "$pin_client" > "$build/positive-server.log" 2>&1 &
sp=$!; pids="$pids $sp"
wait_ready "$build/positive-server.log"
"$build/peer_auth_client" verify-client "$sock" "$pin_server" > "$build/positive-client.log" 2>&1
wait "$sp"
expect "$build/positive-server.log" '^RESULT=OK$'
expect "$build/positive-client.log" '^CLIENT_RESULT=OK$'
expect "$build/positive-client.log" '^CLIENT_RESPONSE=OK$'
printf 'PASS: signed Swift server and signed Swift client verify each other\n'

# 2. Wrong pin fails at the pinned requirement stage with -67050 (errSecCSReqFailed).
sock="$sockdir/wrongpin.sock"
"$build/peer_auth_server" verify-server "$sock" "$pin_client" > "$build/wrongpin-server.log" 2>&1 &
sp=$!; pids="$pids $sp"
wait_ready "$build/wrongpin-server.log"
"$build/peer_auth_client" verify-client "$sock" "$pin_control" > "$build/wrongpin-client.log" 2>&1
wait "$sp"
expect "$build/wrongpin-server.log" '^RESULT=OK$'
expect "$build/wrongpin-client.log" '^CLIENT_RESULT=DENIED denial=unauthorized_peer stage=validity osstatus=-67050'
printf 'PASS: wrong exact pin is rejected with stage validity and OSStatus -67050\n'

# 3. A different signed process is an unauthorized peer.
sock="$sockdir/unauthorized.sock"
"$build/peer_auth_server" verify-server "$sock" "$pin_client" > "$build/unauthorized-server.log" 2>&1 &
sp=$!; pids="$pids $sp"
wait_ready "$build/unauthorized-server.log"
"$build/peer_auth_control" connect "$sock" > "$build/unauthorized-client.log" 2>&1
wait "$sp"
expect "$build/unauthorized-server.log" \
    '^RESULT=DENIED denial=unauthorized_peer stage=validity osstatus=-67050'
expect "$build/unauthorized-client.log" '^CONTROL_RESPONSE=DENIED$'
printf 'PASS: a differently signed peer is rejected as unauthorized\n'

# 4. Production Rust verifier against a real signed running peer.
sock="$sockdir/rust.sock"
"$build/peer_auth_server" listen "$sock" 2 > "$build/rust-server.log" 2>&1 &
sp=$!; pids="$pids $sp"
wait_ready "$build/rust-server.log"
# Unreadable peer binary: Security.framework cannot read it, so the verifier
# must fail closed at guest_lookup with OSStatus 100013 (permission denied).
sock_unreadable="$sockdir/rust-unreadable.sock"
bin_unreadable="$build/peer_auth_unreadable"
cp "$build/peer_auth_server" "$bin_unreadable"
/usr/bin/codesign --force --sign - --identifier com.aegis.qual.peer_auth_unreadable \
    "$bin_unreadable" >/dev/null 2>&1
/usr/bin/codesign --verify --strict "$bin_unreadable"
pin_unreadable=$(/usr/bin/codesign -dv --verbose=4 "$bin_unreadable" 2>&1 | \
    /usr/bin/sed -n 's/^CDHash=//p')
"$bin_unreadable" listen "$sock_unreadable" 1 > "$build/rust-unreadable.log" 2>&1 &
sp2=$!; pids="$pids $sp2"
wait_ready "$build/rust-unreadable.log"
/bin/chmod 000 "$bin_unreadable"
AEGIS_PEER_AUTH_SOCKET="$sock" \
AEGIS_PEER_AUTH_PIN="$pin_server" \
AEGIS_PEER_AUTH_WRONG_PIN="$pin_client" \
AEGIS_PEER_AUTH_UNREADABLE_SOCKET="$sock_unreadable" \
AEGIS_PEER_AUTH_UNREADABLE_PIN="$pin_unreadable" \
    cargo test --locked --manifest-path "$root/src-tauri/Cargo.toml" \
    conversation_service::tests::signed_peer_verification_qualification \
    -- --ignored --nocapture > "$build/rust-test.log" 2>&1
wait "$sp"
wait "$sp2"
/bin/chmod 600 "$bin_unreadable"
expect "$build/rust-test.log" 'test conversation_service::tests::signed_peer_verification_qualification ... ok'
printf 'PASS: production Rust verifier accepts the signed peer, rejects a wrong pin with -67050, and rejects an unreadable peer at guest_lookup with 100013\n'

if [ "$failed" != 0 ]; then
    printf 'FAIL: peer authentication qualification failed\n' >&2
    exit 1
fi
printf 'PEER_AUTH_QUALIFICATION=PASS\n'
