"""Observe the exact Phase 2.3 stage. The signed UID 502 peer triggers the model."""

import fcntl
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import time

STAGE = Path("/Users/Shared/AEGIS-phase23.DkkXKm6W")
LABEL = "com.aegis.phase23.DkkXKm6W"
JOB = "gui/501/" + LABEL
SUPERVISION = STAGE / "supervision"
ACTIVATION = SUPERVISION / "activate.sock"
IPC = STAGE / "ipc.sock"
LOG = SUPERVISION / "qualification.log"
RUNNER = "/Users/exampleuser/Library/Application Support/AEGIS/Inference Runtimes/ollama-0.40.21-llama-b12973/llama-server"
MODEL = "/Users/exampleuser/Projects/AEGIS/local-ai-evaluation/models/blobs/sha256-8ecb5d4ad6172c63f9cbf1a07a04e525985a8a11a6e516da02b674c4010de716"
BACKEND = str(STAGE / "server")
GUARDIAN = str(STAGE / "guardian")
PINS = {
    "server": "241009b1a6ad90f82ad86173a325b4b800233d79",
    "client": "4f8105aabd8c7b47cd595e551edb062608cef5d3",
    "guardian": "ca7eb714a0b06c50bb447adcf181a85d63554865",
}
ACTIVATED = "phase23 stage=containment_and_runner_pin result=PASS"
READY = "phase23 stage=listen result=READY"
AUTHENTICATED = "phase23 stage=server_authenticated result=PASS"
REPLY = "phase23 stage=confirmed_cleanup_and_response result=PASS"
IPC_CLEANUP = "phase23 stage=ipc_socket_cleanup result=PASS"
CLIENT_ACL = ("0: user:AEGISaegis allow write",)


def call(*args, timeout=3, check=True):
    return subprocess.run(args, text=True, capture_output=True, timeout=timeout, check=check)


def process(pid):
    result = call("/bin/ps", "-p", str(pid), "-o", "pid=,uid=,ppid=,pgid=,comm=", check=False)
    if not result.stdout.strip():
        return None
    pid, uid, parent, group, executable = result.stdout.strip().split(None, 4)
    return int(pid), int(uid), int(parent), int(group), executable


def server_identity(pid, uid, executable):
    if process(pid) != (pid, uid, 1, pid, executable):
        raise RuntimeError("BACKEND_PROCESS_GROUP_OR_IDENTITY_MISMATCH")


def endpoint(path, uid=501):
    info = path.lstat()
    if not stat.S_ISSOCK(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600 or info.st_uid != uid:
        raise RuntimeError("SOCKET_OWNER_TYPE_OR_MODE_MISMATCH")
    return info.st_dev, info.st_ino


def acl(path):
    listing = call("/bin/ls", "-lde", str(path)).stdout.splitlines()
    return tuple(line.strip() for line in listing[1:])


def socket_policy(path, expected, uid=501):
    identity = endpoint(path, uid)
    if acl(path) != expected:
        raise RuntimeError("SOCKET_ACL_MISMATCH")
    if endpoint(path, uid) != identity:
        raise RuntimeError("SOCKET_NODE_CHANGED")
    return identity


def latest_lines(log, prior):
    data = log.read_bytes()
    if not data.startswith(prior):
        raise RuntimeError("STARTUP_LOG_BASELINE_CHANGED")
    return data[len(prior):].decode().split("\n")[:-1]


def await_ready(pid, uid, executable, log, prior, activation, ipc, until):
    while time.monotonic() < until:
        lines = latest_lines(log, prior)
        if READY in lines:
            if ACTIVATED not in lines[:lines.index(READY)] or AUTHENTICATED in lines:
                raise RuntimeError("INVALID_READINESS_SEQUENCE")
            server_identity(pid, uid, executable)
            sockets = {activation: socket_policy(activation, (), uid),
                       ipc: socket_policy(ipc, CLIENT_ACL, uid)}
            if time.monotonic() < until:
                return sockets
            break
        if not process(pid):
            raise RuntimeError("BACKEND_EXITED_BEFORE_READINESS")
        time.sleep(min(0.05, max(0, until - time.monotonic())))
    raise RuntimeError("READINESS_DEADLINE_EXCEEDED")


def registered():
    result = call("/bin/launchctl", "print", JOB, check=False)
    if result.returncode == 0:
        return result.stdout
    if result.returncode == 113 and "Could not find service" in result.stderr:
        return None
    raise RuntimeError("CANNOT_CONFIRM_EXACT_JOB_STATE")


def require_single_run(state):
    if re.findall(r"^\s*runs = ([0-9]+)\s*$", state or "", re.M) != ["1"]:
        raise RuntimeError("SINGLE_RUN_UNCONFIRMED")


def workers():
    result = call("/bin/ps", "-axo", "pid=,uid=,pgid=,comm=")
    rows = [line.strip().split(None, 3) for line in result.stdout.splitlines() if line.strip()]
    return [row for row in rows if len(row) == 4 and
            (row[3] in (BACKEND, GUARDIAN, RUNNER) or row[3].rsplit("/", 1)[-1] in ("llama-server", "model-fixture"))]


def runtimes():
    seen = []
    for prefix in ("aegis-model-probe.*", "aegis-qualification-mock.*"):
        for path in Path("/private/tmp").glob(prefix):
            try:
                if path.lstat().st_uid == 501:
                    seen.append(path.name)
            except FileNotFoundError:
                continue
    return seen


def preflight():
    if os.getuid() != 501 or os.geteuid() != 501 or call("/usr/bin/id", "-u", "AEGISaegis").stdout.strip() != "502":
        raise RuntimeError("WRONG_ACCOUNTS")
    if call("/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level").stdout.strip() != "1":
        raise RuntimeError("MEMORY_PRESSURE_NOT_NORMAL")
    print(call("/usr/bin/memory_pressure", "-Q").stdout.strip(), flush=True)
    print(call("/usr/sbin/sysctl", "vm.swapusage").stdout.strip(), flush=True)
    if registered() is not None or workers() or runtimes() or any(os.path.lexists(p) for p in (ACTIVATION, IPC)):
        raise RuntimeError("RUNTIME_NOT_CLEAN")
    lock = "/tmp/aegis-model-run-501.lock"
    if os.path.lexists(lock):
        with os.fdopen(os.open(lock, os.O_RDONLY | os.O_NOFOLLOW), "rb") as file:
            lock_stat = os.fstat(file.fileno())
            if (lock_stat.st_uid != 501 or lock_stat.st_nlink != 1 or not stat.S_ISREG(lock_stat.st_mode)
                    or stat.S_IMODE(lock_stat.st_mode) != 0o600):
                raise RuntimeError("MODEL_LOCK_METADATA_MISMATCH")
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
    for part, pin in PINS.items():
        requirement = f'=identifier "com.aegis.phase23.{part}" and cdhash H"{pin}"'
        call("/usr/bin/codesign", "--verify", "--strict", "--arch", "arm64", "-R", requirement, str(STAGE / part))
    call(BACKEND, "--check-runner")
    if acl(STAGE) != ("0: user:AEGISaegis allow search",):
        raise RuntimeError("STAGE_ACL_MISMATCH")
    if (acl(STAGE / "server") != ("0: user:AEGISaegis allow read,readextattr",)
            or acl(STAGE / "client") != ("0: user:AEGISaegis allow read,execute,readextattr",)
            or acl(SUPERVISION)):
        raise RuntimeError("STAGED_ACL_MISMATCH")
    plist = SUPERVISION / (LABEL + ".plist")
    call("/usr/bin/plutil", "-lint", str(plist))
    wanted = {
        "Label": LABEL, "ProgramArguments": [BACKEND, "--approved-real-inference", PINS["client"]],
        "RunAtLoad": False, "LaunchOnlyOnce": True, "KeepAlive": False, "AbandonProcessGroup": False,
        "StandardOutPath": str(LOG), "StandardErrorPath": str(LOG),
        "Sockets": {"Phase23Containment": {"SockPathName": str(ACTIVATION), "SockPathMode": 0o600,
                                          "SockType": "stream", "Passive": True}},
    }
    if plistlib.loads(plist.read_bytes()) != wanted:
        raise RuntimeError("PLIST_POLICY_MISMATCH")
    entry = LOG.lstat()
    if entry.st_uid != 501 or not stat.S_ISREG(entry.st_mode) or stat.S_IMODE(entry.st_mode) != 0o600 or acl(LOG):
        raise RuntimeError("LOG_METADATA_MISMATCH")
    return plist, LOG.read_bytes()


def sample_dependencies(pid, backend_pid):
    peer = process(pid)
    if not peer or peer[1] != 501 or peer[3:] != (backend_pid, RUNNER):
        return "MODEL_CONTAINMENT_UNOBSERVED"
    parent = process(peer[2])
    if not parent or parent[1:] != (501, backend_pid, backend_pid, GUARDIAN):
        return "GUARDIAN_CONTAINMENT_UNOBSERVED"
    print(f"CONTAINMENT_PASS backend={backend_pid} guardian={parent[0]} model={pid} pgid={backend_pid}", flush=True)
    result = call("/usr/sbin/lsof", "-nP", "-a", "-p", str(pid), "-d", "txt", "-Fn", check=False)
    paths = {line[1:] for line in result.stdout.splitlines() if line.startswith("n/")}
    if result.returncode or RUNNER not in paths:
        return "DEPENDENCIES_UNOBSERVED"
    system = ("/System/Library/", "/usr/lib/", "/System/Cryptexes/OS/",
              "/System/Volumes/Preboot/Cryptexes/OS/")
    for path in sorted(paths):
        print("MODEL_MAPPED_PATH", path, flush=True)
    return "PASS" if all(path in (RUNNER, MODEL) or path.startswith(system) for path in paths) else "REVIEW_REQUIRED"


def monitor(pid, prior):
    shown = 0
    observed = "NOT_OBSERVED"
    until = time.monotonic() + 309
    while time.monotonic() < until:
        lines = latest_lines(LOG, prior)
        for line in lines[shown:]:
            if line.startswith("phase23 ") or line == "Model cleanup unconfirmed; review runtime before readmission.":
                print(line, flush=True)
        shown = len(lines)
        match = re.search(r"^phase23 stage=authenticated_model_ready pid=([1-9][0-9]*)$", "\n".join(lines), re.M)
        if match and observed not in ("PASS", "REVIEW_REQUIRED"):
            try:
                observed = sample_dependencies(int(match[1]), pid)
            except subprocess.TimeoutExpired:
                observed = "DEPENDENCIES_UNOBSERVED"
        if not process(pid):
            lines = latest_lines(LOG, prior)
            for line in lines[shown:]:
                if line.startswith("phase23 ") or line == "Model cleanup unconfirmed; review runtime before readmission.":
                    print(line, flush=True)
            response = REPLY in lines and IPC_CLEANUP in lines
            print(f"BENCHMARK_OUTCOME authenticated={int(AUTHENTICATED in lines)} response={int(response)} dependencies={observed}", flush=True)
            return response and observed == "PASS"
        time.sleep(0.20)
    raise RuntimeError("BENCHMARK_DEADLINE_EXCEEDED")


def teardown(sockets):
    for path in (ACTIVATION, IPC):
        if path not in sockets and os.path.lexists(path):
            try:
                sockets[path] = endpoint(path)
            except (RuntimeError, FileNotFoundError):
                pass
    if registered() is not None:
        result = call("/bin/launchctl", "bootout", JOB, timeout=15, check=False)
        print(f"EXACT_JOB_BOOTOUT exit={result.returncode}", flush=True)
    until = time.monotonic() + 10
    while time.monotonic() < until and workers():
        time.sleep(0.15)
    job_present = registered() is not None
    live = workers()
    if not job_present and not live:
        for path, identity in sockets.items():
            if os.path.lexists(path) and endpoint(path) == identity:
                path.unlink()
                print("EXACT_RESIDUAL_SOCKET_REMOVED", path.name, flush=True)
    residual = [path.name for path in (ACTIVATION, IPC) if os.path.lexists(path)]
    unfinished = runtimes()
    print(f"TEARDOWN job_present={int(job_present)} workers={len(live)} sockets={residual} runtime_dirs={unfinished}", flush=True)
    return not (job_present or live or residual or unfinished)


def benchmark():
    plist, prior = preflight()
    sockets = {}
    print("PREFLIGHT_PASS", flush=True)
    try:
        call("/bin/launchctl", "bootstrap", "gui/501", str(plist), timeout=12)
        started = call("/bin/launchctl", "kickstart", "-p", JOB, timeout=15)
        if not started.stdout.strip().isdigit():
            raise RuntimeError("KICKSTART_PID_UNCONFIRMED")
        pid = int(started.stdout.strip())
        sockets = await_ready(pid, 501, BACKEND, LOG, prior, ACTIVATION, IPC, time.monotonic() + 20)
        require_single_run(registered())
        print(f"OPERATOR_READY pid={pid} uid=501 ppid=1 pgid={pid} sockets=0600 ACLs=PASS runs=1", flush=True)
        passed = monitor(pid, prior)
    finally:
        clean = teardown(sockets)
        fixed = process(1701)
        print(f"FIXED_PING_CHECK {'PASS' if fixed and fixed[1] == 502 and fixed[4] == '/Applications/AEGIS Fixed Ping.app/Contents/MacOS/AEGISMessaging' else 'REVIEW'}", flush=True)
    return passed and clean


if __name__ == "__main__":
    if sys.argv[1:] != ["--approved-one-shot"]:
        sys.exit("This exact stage requires explicit benchmark approval.")
    try:
        sys.exit(0 if benchmark() else 1)
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"MONITOR_STOP {error}")
