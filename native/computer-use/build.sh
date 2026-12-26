#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
source_dir="$root/native/computer-use"
output_dir="$root/.build/computer-use"
mkdir -p "$output_dir"
# Ad-hoc signatures are tied to an exact code hash. Never overwrite a fixture
# that may have been granted TCC access; every invocation builds separately.
run_dir=$(mktemp -d "$output_dir/build.XXXXXXXX")
bundle="$run_dir/AEGIS Capture Recovery.app"
mkdir -p "$bundle/Contents/MacOS"
swiftc -swift-version 5 "$source_dir/Policy.swift" "$source_dir/PolicyTests.swift" -o "$run_dir/policy-tests"
"$run_dir/policy-tests"
swiftc -swift-version 5 "$source_dir/Policy.swift" "$source_dir/LocalModel.swift" "$source_dir/FixtureApp.swift" \
    -framework AppKit -framework ApplicationServices -framework CoreGraphics -framework ImageIO -framework ScreenCaptureKit \
    -o "$bundle/Contents/MacOS/AEGISFixture"
cp "$source_dir/Info.plist" "$bundle/Contents/Info.plist"
codesign --force --sign "${AEGIS_FIXTURE_SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
printf 'Built %s\n' "$bundle"
codesign -dr - "$bundle" 2>&1
