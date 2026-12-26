"""Run a disposable mock stage, with no launcher for the real candidate."""
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time

stage, build = map(pathlib.Path, sys.argv[1:3])
pin = sys.argv[3]
if stage.parent != pathlib.Path("/Users/Shared") or not stage.name.startswith("AEGIS-phase23."):
    raise SystemExit("Unexpected staging path")
if not re.fullmatch(r"[a-f0-9]{40}", pin) or (stage / "supervision").exists():
    raise SystemExit("Synthetic fixture configuration required")
if not (stage / "model-fixture").is_file() or stage.stat().st_uid != os.getuid():
    raise SystemExit("Synthetic fixture identity missing")

def run(*, fail_backend):
    server_mode = "--mock-backend-failure" if fail_backend else "--mock"
    client_args = ["--expect-backend-failure"] if fail_backend else []
    with tempfile.TemporaryFile() as log:
        server = subprocess.Popen(
            [str(stage / "server"), server_mode, pin], stdout=log, stderr=subprocess.STDOUT,
            env={**os.environ, "GGML_BACKEND_PATH": "/unavailable-fixture-plugin.so",
                 "LLAMA_ARG_HOST": "127.0.0.1", "AEGIS_FIXTURE_SENTINEL": "must-not-reach-model"},
        )
        def server_output():
            return os.pread(log.fileno(), 65536, 0).decode()

        try:
            ready_by = time.monotonic() + 8
            while "stage=listen result=READY" not in server_output():
                if server.poll() is not None or time.monotonic() >= ready_by:
                    raise SystemExit("Qualification fixture did not become ready")
                time.sleep(0.02)
            client = subprocess.run(
                [str(stage / "client"), *client_args], capture_output=True, text=True, timeout=35,
            )
            print(client.stdout, end="")
            status = server.wait(timeout=5)
            output = server_output()
            if (
                client.returncode != 0 or status != int(fail_backend)
                or "stage=synthetic_ping result=PASS" not in client.stdout
                or "stage=client_replay_cleanup result=PASS" not in client.stdout
                or "stage=ipc_socket_cleanup result=PASS" not in output
                or os.path.lexists(stage / "ipc.sock")
            ):
                raise SystemExit("Qualification fixture IPC, PING, or cleanup check failed")
            if fail_backend:
                if "stage=client_observed_backend_failure result=PASS" not in client.stdout:
                    raise SystemExit("Backend failure was not observed")
            elif (client.stdout.count("raw_tokens_per_second=20.00") != 3
                  or "stage=confirmed_cleanup_and_response result=PASS" not in output):
                raise SystemExit("Qualification fixture measurement check failed")
            else:
                print("phase23 stage=clean_runner_cwd_and_environment result=PASS")
        finally:
            if server.poll() is None:
                server.terminate()
                server.wait(timeout=5)
            print(server_output(), end="")

run(fail_backend=False)
run(fail_backend=True)
for executable in ("InferenceLifecycleTests", "InferenceFailureTests"):
    subprocess.run([str(build / executable)], check=True, timeout=45)
subprocess.run([str(build / "PilotPipelineTests"), sys.argv[4]], check=True, timeout=120)
for file in ("server", "client", "guardian", "model-fixture"):
    (stage / file).unlink()
stage.rmdir()
print("phase23 stage=mock_fixture_cleanup result=PASS")
