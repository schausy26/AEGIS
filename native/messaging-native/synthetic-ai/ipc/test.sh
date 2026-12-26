#!/bin/sh
set -eu
fixtures=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
manifest=$("$fixtures/stage.sh" --same-uid)
stage=$(printf '%s\n' "$manifest" | /usr/bin/sed -n 's/^PHASE22_STAGE=//p')
pin=$(printf '%s\n' "$manifest" | /usr/bin/sed -n 's/^CLIENT_CDHASH=//p')
printf 'Local fixture: %s\n' "$stage"
/usr/bin/python3 - "$stage" "$pin" <<'PY'
import os
import pathlib
import stat
import subprocess
import sys
import tempfile
import time

stage = pathlib.Path(sys.argv[1])
pin = sys.argv[2]
if stage.parent != pathlib.Path("/Users/Shared") or not stage.name.startswith("AEGIS-phase22."):
    raise SystemExit("Unexpected staging location")
info = stage.lstat()
if info.st_uid != os.getuid() or not stat.S_ISDIR(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o700:
    raise SystemExit("Unexpected staging ownership or mode")

def record(output):
    for line in output.splitlines():
        if line.startswith("phase22 "):
            print(line)

def run(client_arguments, expected):
    with tempfile.TemporaryFile() as server_log:
        server = subprocess.Popen(
            [str(stage / "server"), pin], stdout=server_log, stderr=subprocess.STDOUT,
        )
        def server_text():
            # The reader and subprocess share a descriptor. pread leaves its
            # write offset unchanged while checking readiness.
            return os.pread(server_log.fileno(), 65536, 0).decode()

        try:
            ready_by = time.monotonic() + 8
            while "stage=listen result=READY" not in server_text():
                if server.poll() is not None or time.monotonic() >= ready_by:
                    raise SystemExit("Server readiness failed")
                time.sleep(0.02)
            client = subprocess.run(
                [str(stage / "client"), *client_arguments], capture_output=True, text=True, timeout=15,
            )
            record(client.stdout)
            status = server.wait(timeout=5)
            log = server_text()
            if status != expected or "stage=socket_cleanup result=PASS" not in log:
                raise SystemExit("Unexpected server exit or socket teardown")
            if os.path.lexists(stage / "probe.sock"):
                raise SystemExit("Fixture socket remains")
            if expected == 0:
                if client.returncode or "stage=client_suite result=PASS" not in client.stdout:
                    raise SystemExit("Client suite failed")
            elif "stage=server_failed result=UNEXPECTED_FIXTURE_RESULT" not in log:
                raise SystemExit("Unexpected failure category")
        finally:
            if server.poll() is None:
                server.terminate()
                server.wait(timeout=5)
            record(server_text())

run([], 0)
# Give the server a correctly pinned client at the step reserved for the
# unpinned control. The fixture must fail and remove its exact socket.
run(["--expect-refusal"], 1)
for name in ("server", "client", "unpinned-client"):
    (stage / name).unlink()
stage.rmdir()
print("phase22 stage=local_failure_and_staging_cleanup result=PASS")
PY
