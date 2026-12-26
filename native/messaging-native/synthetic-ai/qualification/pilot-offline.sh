#!/bin/sh
# Offline Phase 2.6 simulation, diagnostics and readiness orchestration.
# No Messages access, model execution, download, permission change or deployment.
# Modes: --full (default), --quick, --diagnostics-only, --console-tests,
#        --report-only. See pilot-offline.py for the full description.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
exec /usr/bin/python3 -B "$q/pilot-offline.py" "$@"
