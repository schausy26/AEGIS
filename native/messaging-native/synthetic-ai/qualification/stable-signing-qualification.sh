#!/bin/sh
# Offline stable-signing qualification for the permanent AEGIS listener.
# Builds two independent candidates with the same local identity and fixed
# bundle identifier, then verifies signatures, certificates, designated
# requirements and bundled resources. No install, launch, trust change,
# keychain change, TCC change, Messages or Crimson Hub access.
set -eu

q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
root=$(CDPATH= cd -- "$q/../../../.." && pwd)
[ "$( /usr/bin/id -u )" = 501 ]
[ "$( /usr/bin/uname -m )" = arm64 ]
[ "$( /usr/bin/id -u AEGISaegis )" = 502 ]

identity=${AEGIS_SIGN_IDENTITY:-AEGIS Development}
fingerprint=${AEGIS_SIGN_FINGERPRINT:-354594A91293C355EEBAE71032F06735805C34D4}
identifier=${AEGIS_APP_IDENTIFIER:-com.aegis.conversation.service}

case "$identifier" in
    *[!A-Za-z0-9.-]*|'')
        printf '%s\n' 'REFUSED: AEGIS_APP_IDENTIFIER must use letters, digits, dots or hyphens' >&2
        exit 2
        ;;
esac
printf '%s\n' "$fingerprint" | /usr/bin/grep -E '^[0-9A-Fa-f]{40}$' >/dev/null || {
    printf '%s\n' 'REFUSED: AEGIS_SIGN_FINGERPRINT must be 40 hex characters' >&2
    exit 2
}
fp_upper=$(printf '%s' "$fingerprint" | /usr/bin/tr 'a-f' 'A-F')
fp_lower=$(printf '%s' "$fingerprint" | /usr/bin/tr 'A-F' 'a-f')
matches=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null | \
    /usr/bin/grep -F "$fp_upper \"$identity\"" | /usr/bin/wc -l | /usr/bin/tr -d ' ')
[ "$matches" = 1 ] || {
    printf 'REFUSED: signing identity does not match fingerprint: %s\n' "$identity" >&2
    exit 2
}

work=$(/usr/bin/mktemp -d "$root/.build/stable-signing.XXXXXXXX")
emptyhome="$work/empty-home"
/bin/mkdir -m 700 "$emptyhome"
/bin/mkdir -m 700 "$work/certs"
printf 'SIGNING_IDENTITY=%s\nSIGNING_FINGERPRINT=%s\nBUNDLE_IDENTIFIER=%s\nQUALIFICATION_WORK=%s\n' \
    "$identity" "$fp_upper" "$identifier" "$work"

field() {
    /usr/bin/sed -n "s/^$2=//p" "$1" | /usr/bin/tail -n 1
}

requirement() {
    printf 'identifier "%s" and certificate root = H"%s"' "$1" "$fp_lower"
}

build_candidate() {
    n=$1
    log="$work/candidate$n.log"
    AEGIS_SIGN_IDENTITY="$identity" \
    AEGIS_SIGN_FINGERPRINT="$fp_upper" \
    AEGIS_APP_IDENTIFIER="$identifier" \
        /bin/sh "$q/stage.sh" --conversation-candidate >"$log" 2>&1 || {
        printf 'CANDIDATE_%s_BUILD=FAIL\n' "$n" >&2
        /bin/cat "$log" >&2
        exit 1
    }
    /usr/bin/grep -F 'phase40b stage=candidate_selftest result=PASS' "$log" >/dev/null || {
        printf 'CANDIDATE_%s_SELFTEST=MISSING\n' "$n" >&2
        /bin/cat "$log" >&2
        exit 1
    }
    stage=$(field "$log" QUALIFICATION_STAGE)
    app="$stage/AEGIS Conversation Pilot.app"
    app_identifier=$(field "$log" APP_IDENTIFIER)
    mode=$(field "$log" SIGNING_MODE)
    receipt_fp=$(field "$log" SIGNING_FINGERPRINT)
    receipt_req=$(field "$log" DESIGNATED_REQUIREMENT)
    app_pin=$(field "$log" CLIENT_CDHASH)
    server_pin=$(field "$log" SERVER_CDHASH)
    guardian_pin=$(field "$log" GUARDIAN_CDHASH)
    [ -n "$stage" ] && [ -d "$stage" ] && [ -d "$app" ]
    [ "$app_identifier" = "$identifier" ]
    [ "$mode" = identity ]
    [ "$receipt_fp" = "$fp_upper" ]
    [ "$receipt_req" = "$(requirement "$identifier")" ]
    eval "stage$n=\$stage"
    eval "app$n=\$app"
    eval "app_pin$n=\$app_pin"
    eval "server_pin$n=\$server_pin"
    eval "guardian_pin$n=\$guardian_pin"
    printf 'CANDIDATE_%s_STAGE=%s\n' "$n" "$stage"
    printf 'CANDIDATE_%s_APP=%s\n' "$n" "$app"
    printf 'CANDIDATE_%s_SELFTEST=PASS\n' "$n"
}

extract_cert() {
    path=$1
    label=$2
    dir="$work/certs/$label"
    /bin/mkdir -m 700 "$dir"
    /usr/bin/codesign -d --extract-certificates="$dir/cert" "$path" >/dev/null 2>&1
    [ -f "$dir/cert0" ]
    cert="$dir/cert0"
    certfp=$(/usr/bin/openssl x509 -inform DER -in "$cert" -noout -fingerprint -sha1 | \
        /usr/bin/sed -n 's/^SHA1 Fingerprint=//p' | /usr/bin/tr -d ':' | /usr/bin/tr 'a-f' 'A-F')
    [ "$certfp" = "$fp_upper" ]
    subject=$(/usr/bin/openssl x509 -inform DER -in "$cert" -noout -subject | /usr/bin/sed 's/^subject= //')
    issuer=$(/usr/bin/openssl x509 -inform DER -in "$cert" -noout -issuer | /usr/bin/sed 's/^issuer= //')
    [ "$subject" = "$issuer" ]
    case "$subject" in
        *"/CN=$identity"*) ;;
        *) return 1 ;;
    esac
    /usr/bin/openssl x509 -inform DER -in "$cert" -noout -checkend 0 >/dev/null
    pem="$dir/cert.pem"
    /usr/bin/openssl x509 -inform DER -in "$cert" -out "$pem"
    HOME="$emptyhome" /usr/bin/security verify-cert -p codeSign -L -c "$pem" >/dev/null 2>&1
    eval "cert_subject_$label=\$subject"
}

verify_signed() {
    path=$1
    label=$2
    expected_id=$3
    expected_pin=$4
    deep=$5
    req="=identifier \"$expected_id\" and certificate root = H\"$fp_lower\""
    if [ "$deep" = deep ]; then
        /usr/bin/codesign --verify --deep --strict "$path"
        HOME="$emptyhome" /usr/bin/codesign --verify --deep --strict -R "$req" "$path"
    else
        /usr/bin/codesign --verify --strict "$path"
        HOME="$emptyhome" /usr/bin/codesign --verify --strict -R "$req" "$path"
    fi
    /usr/bin/codesign --verify --strict -R "$req" "$path"
    observed_id=$(/usr/bin/codesign -dvvv "$path" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')
    observed_pin=$(/usr/bin/codesign -dvvv "$path" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')
    observed_req=$(/usr/bin/codesign -d -r- "$path" 2>&1 | \
        /usr/bin/sed -n -e 's/^designated => //p' -e 's/^# designated => //p')
    [ "$observed_id" = "$expected_id" ]
    [ "$observed_pin" = "$expected_pin" ]
    [ "$observed_req" = "$(requirement "$expected_id")" ]
    extract_cert "$path" "$label"
    printf 'VERIFY_%s_IDENTIFIER=%s\nVERIFY_%s_CDHASH=%s\nVERIFY_%s_REQUIREMENT=%s\nVERIFY_%s_CERTIFICATE=SELF_SIGNED_MATCH\nVERIFY_%s_EMPTY_HOME=PASS\n' \
        "$label" "$observed_id" "$label" "$observed_pin" "$label" "$observed_req" \
        "$label" "$label"
}

verify_app_resources() {
    app=$1
    label=$2
    [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" = "$identifier" ]
    [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")" = AEGISMessaging ]
    [ -x "$app/Contents/MacOS/AEGISMessaging" ]
    [ -d "$app/Contents/Resources/crimson-hour" ]
    [ -z "$(/usr/bin/find "$app/Contents/Resources/crimson-hour" -type l -print)" ]
    [ "$(/bin/ls -1 "$app/Contents/Resources/crimson-hour" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 5 ]
    for module in bridge.mjs dashboard.mjs fixture.mjs sessions.mjs snapshot.mjs; do
        /usr/bin/cmp -s "$root/native/crimson-hour/$module" \
            "$app/Contents/Resources/crimson-hour/$module"
        [ "$(/usr/bin/stat -f %Lp "$app/Contents/Resources/crimson-hour/$module")" = 644 ]
    done
    [ -f "$app/Contents/_CodeSignature/CodeResources" ]
    printf 'VERIFY_%s_BUNDLED_RESOURCES=PASS\n' "$label"
}

build_candidate 1
build_candidate 2

[ "$app_pin1" != "$app_pin2" ] || {
    printf '%s\n' 'REFUSED: the two candidate CDHashes are equal' >&2
    exit 1
}
printf 'CANDIDATE_1_CDHASH=%s\nCANDIDATE_2_CDHASH=%s\n' "$app_pin1" "$app_pin2"
printf 'CDHASHES_DIFFER=YES\n'

verify_signed "$app1" APP1 "$identifier" "$app_pin1" deep
verify_signed "$app2" APP2 "$identifier" "$app_pin2" deep
verify_signed "$stage1/server" SERVER1 com.aegis.phase25.server "$server_pin1" plain
verify_signed "$stage2/server" SERVER2 com.aegis.phase25.server "$server_pin2" plain
verify_signed "$stage1/guardian" GUARDIAN1 com.aegis.phase25.guardian "$guardian_pin1" plain
verify_signed "$stage2/guardian" GUARDIAN2 com.aegis.phase25.guardian "$guardian_pin2" plain

verify_app_resources "$app1" APP1
verify_app_resources "$app2" APP2

printf 'STABLE_REQUIREMENT=identifier "%s" and certificate root = H"%s"\n' "$identifier" "$fp_lower"
printf 'SAME_STABLE_REQUIREMENT=YES\nRESOURCE_INTEGRITY=PASS\n'
printf 'TRUST_SETTINGS_USER_ONLY=%s\n' "$(/usr/bin/security dump-trust-settings 2>/dev/null | /usr/bin/sed -n 's/^Cert 0: //p')"
printf 'PERMANENT_BUNDLE_IDENTIFIER=%s\n' "$identifier"
