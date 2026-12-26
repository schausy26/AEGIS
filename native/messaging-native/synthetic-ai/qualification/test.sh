#!/bin/sh
set -eu
qual=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
receipt=$("$qual/stage.sh" --mock)
stage=$(printf '%s\n' "$receipt" | /usr/bin/sed -n 's/^QUALIFICATION_STAGE=//p')
build=$(printf '%s\n' "$receipt" | /usr/bin/sed -n 's/^QUALIFICATION_BUILD=//p')
pin=$(printf '%s\n' "$receipt" | /usr/bin/sed -n 's/^CLIENT_CDHASH=//p')
pipeline_pin=$(printf '%s\n' "$receipt" | /usr/bin/sed -n 's/^PIPELINE_CDHASH=//p')
/usr/bin/python3 "$qual/test-mock.py" "$stage" "$build" "$pin" "$pipeline_pin"
