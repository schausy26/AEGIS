#!/bin/sh
# Launch an already approved fixture through macOS, without rebuilding it.
set -eu
if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then
    printf 'Usage: %s /absolute/path/to/AEGIS\ Capture\ Recovery.app\n' "$0" >&2
    exit 2
fi
bundle=$1
case "$bundle" in /*) ;; *) printf 'Use an absolute bundle path.\n' >&2; exit 2;; esac
identifier=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$bundle/Contents/Info.plist")
if [ "$identifier" != 'com.aegis.computer-use-capture-recovery.dev' ]; then
    printf 'Not the AEGIS capture recovery fixture.\n' >&2
    exit 2
fi
/usr/bin/codesign --verify --strict "$bundle"
printf 'Opening the selected fixture. Quit any existing instance first to change its launch context.\n'
exec /usr/bin/open -a "$bundle"
