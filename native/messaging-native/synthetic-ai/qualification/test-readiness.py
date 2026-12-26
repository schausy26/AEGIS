"""Exercise the production observer without launchd, Messages, or a model."""

from contextlib import contextmanager
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

from observe import (ACTIVATED, READY, CLIENT_ACL, await_ready, acl, call, endpoint,
                     process, require_single_run, server_identity, socket_policy)


def rejects(action, reason):
    try:
        action()
    except RuntimeError as error:
        assert str(error) == reason, error
    else:
        raise AssertionError(reason + " was accepted")


@contextmanager
def reparented_fixture(*, separate_group):
    read_fd, write_fd = os.pipe()
    try:
        # The short launcher exits. EOF on the owned pipe then ends cat cleanly.
        code = ("import subprocess, sys; "
                "p = subprocess.Popen(['/bin/cat'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,"
                " start_new_session=sys.argv[1] == 'yes'); print(p.pid)")
        result = subprocess.run([sys.executable, "-c", code, "yes" if separate_group else "no"],
                                stdin=read_fd, capture_output=True, text=True, timeout=3, check=True)
        pid = int(result.stdout.strip())
    finally:
        os.close(read_fd)
        if "pid" not in locals():
            os.close(write_fd)
    try:
        until = time.monotonic() + 1
        while time.monotonic() < until and process(pid)[2] != 1:
            time.sleep(0.02)
        yield pid
    finally:
        os.close(write_fd)
        until = time.monotonic() + 2
        while time.monotonic() < until and process(pid):
            time.sleep(0.02)
        assert not process(pid), "Fixture child survived EOF"


def main():
    uid = os.getuid()
    assert uid == 501
    with tempfile.TemporaryDirectory(prefix="aegis-ready.", dir="/tmp") as tmp, reparented_fixture(separate_group=True) as pid:
        root = Path(tmp)
        (root / "supervision").mkdir(mode=0o700)
        activation, ipc = root / "supervision" / "activate.sock", root / "ipc.sock"
        log = root / "qualification.log"
        ready = (ACTIVATED + "\n" + READY + "\n").encode()
        log.write_bytes(ready)

        def wait(prior=ready, seconds=0.25):
            return await_ready(pid, uid, "/bin/cat", log, prior, activation, ipc, time.monotonic() + seconds)

        rejects(wait, "READINESS_DEADLINE_EXCEEDED")
        with socket.socket(socket.AF_UNIX) as a, socket.socket(socket.AF_UNIX) as b:
            def publish():
                for sock, path in ((a, activation), (b, ipc)):
                    sock.bind(str(path))
                    path.chmod(0o600)
                    sock.listen(1)
                call("/bin/chmod", "+a", "user:AEGISaegis allow write", str(ipc))
                with log.open("ab") as out:
                    out.write(ready)

            assert not activation.exists() and not ipc.exists()
            timer = threading.Timer(0.15, publish)
            timer.start()
            start = time.monotonic()
            try:
                observed = wait(seconds=2)
                assert time.monotonic() - start >= 0.10
            finally:
                timer.join()
            assert observed == {activation: endpoint(activation), ipc: endpoint(ipc)}
            # The combined output is sorted even when activation is passed first.
            combined = call("/bin/ls", "-lde", str(activation), str(ipc)).stdout.splitlines()
            assert str(ipc) in combined[0] and combined[1].strip() == CLIENT_ACL[0]
            assert acl(activation) == () and acl(ipc) == CLIENT_ACL
            rejects(lambda: endpoint(ipc, 502), "SOCKET_OWNER_TYPE_OR_MODE_MISMATCH")
            ipc.chmod(0o620)
            rejects(wait, "SOCKET_OWNER_TYPE_OR_MODE_MISMATCH")
            ipc.chmod(0o600)
            call("/bin/chmod", "-a", "user:AEGISaegis allow write", str(ipc))
            rejects(wait, "SOCKET_ACL_MISMATCH")
            call("/bin/chmod", "+a", "user:AEGISaegis allow write", str(ipc))
            call("/bin/chmod", "+a", "user:AEGISaegis allow read", str(activation))
            rejects(wait, "SOCKET_ACL_MISMATCH")
            call("/bin/chmod", "-a", "user:AEGISaegis allow read", str(activation))
            alias = root / "alias"
            alias.symlink_to(ipc)
            rejects(lambda: socket_policy(alias, CLIENT_ACL), "SOCKET_OWNER_TYPE_OR_MODE_MISMATCH")
            log.write_bytes(ready + (READY + "\n").encode())
            rejects(wait, "INVALID_READINESS_SEQUENCE")
            log.write_bytes(ready[:-1])
            rejects(wait, "STARTUP_LOG_BASELINE_CHANGED")
            log.write_bytes(ready + (ACTIVATED + "\n" + READY).encode())
            rejects(wait, "READINESS_DEADLINE_EXCEEDED")
        rejects(lambda: server_identity(pid, 502, "/bin/cat"), "BACKEND_PROCESS_GROUP_OR_IDENTITY_MISMATCH")
        rejects(lambda: server_identity(pid, uid, "/bin/sleep"), "BACKEND_PROCESS_GROUP_OR_IDENTITY_MISMATCH")
        # A direct child with its own PGID still has the wrong parent.
        child = subprocess.Popen(["/bin/cat"], stdin=subprocess.PIPE, start_new_session=True)
        try:
            rejects(lambda: server_identity(child.pid, uid, "/bin/cat"), "BACKEND_PROCESS_GROUP_OR_IDENTITY_MISMATCH")
        finally:
            child.communicate(timeout=2)
        with reparented_fixture(separate_group=False) as wrong_group:
            assert process(wrong_group)[2] == 1 and process(wrong_group)[3] != wrong_group
            rejects(lambda: server_identity(wrong_group, uid, "/bin/cat"), "BACKEND_PROCESS_GROUP_OR_IDENTITY_MISMATCH")
    require_single_run("\tstate = running\n\truns = 1\n")
    for state in (None, "runs = 0", "runs = 2", "runs = 1\nruns = 1"):
        rejects(lambda: require_single_run(state), "SINGLE_RUN_UNCONFIRMED")
    print("READINESS_FIXTURES_PASS endpoints=owner,mode,type,per-path-acl,symlink containment=uid,parent,group,executable timing=delayed,stale,partial,timeout runs=one cleanup=PASS")


if __name__ == "__main__":
    main()
