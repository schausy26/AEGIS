#!/bin/sh
set -eu
umask 077

source_app=/Applications/Ollama.app
resources="$source_app/Contents/Resources"
source_runner="$resources/llama-server"
support='/Users/exampleuser/Library/Application Support'
base="$support/AEGIS"
runtimes="$base/Inference Runtimes"
version="$runtimes/ollama-0.40.21-llama-b12973"
copy="$version/llama-server"
digest=6b4a17e267855495cfe0f5c0eda326961860e7078a8086b58c106059c2911b21
pin=0f82e45f0ac6b8798d72d05be69e09580b0ead22
requirement="=anchor apple generic and certificate leaf[subject.OU] = \"3MU9H2V9Y9\" and identifier \"ai.ollama.ollama\" and cdhash H\"$pin\""

verify_runner() {
    [ -f "$1" ] && [ ! -L "$1" ]
    [ "$(/usr/bin/stat -f %z "$1")" = 21939744 ]
    [ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d ' ' -f 1)" = "$digest" ]
    /usr/bin/codesign --verify --strict --arch arm64 -R "$requirement" "$1"
}

private_directory() {
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then
        /bin/mkdir -m 700 "$1"
    fi
    [ -d "$1" ] && [ ! -L "$1" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$1")" = 501:700 ]
    [ "$(/bin/ls -lde "$1" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 1 ]
}

[ "$(/usr/bin/id -u)" = 501 ] && [ "$(/usr/bin/uname -m)" = arm64 ]
[ "$(cd "$support" && /bin/pwd -P)" = "$support" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$source_app/Contents/Info.plist")" = 0.40.21 ]
/usr/bin/codesign --verify --deep --strict "$source_app"
verify_runner "$source_runner"

private_directory "$base"
private_directory "$runtimes"
# Reserve the literal version directory without replacing any existing payload.
/bin/mkdir -m 700 "$version"
/bin/mkdir -m 700 "$version/licenses"
/usr/bin/ditto --rsrc --extattr --qtn "$source_runner" "$copy"
/bin/chmod 500 "$copy"
for notice in "$resources/"*LICENSE* "$resources/"*NOTICE*; do
    [ -f "$notice" ] && [ ! -L "$notice" ]
    /usr/bin/ditto --rsrc --extattr --qtn "$notice" "$version/licenses/${notice##*/}"
    /bin/chmod 400 "$version/licenses/${notice##*/}"
done
/bin/chmod 500 "$version/licenses"

[ "$(/usr/bin/stat -f '%u:%Lp:%l' "$copy")" = 501:500:1 ]
[ "$(/bin/ls -lde "$version" "$copy" "$version/licenses" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 3 ]
/usr/bin/cmp -s "$source_runner" "$copy"
verify_runner "$source_runner"
verify_runner "$copy"
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$source_app/Contents/Info.plist")" = 0.40.21 ]
printf 'RUNNER_PATH=%s\nRUNNER_SHA256=%s\nRUNNER_ARM64_CDHASH=%s\n' "$copy" "$digest" "$pin"
