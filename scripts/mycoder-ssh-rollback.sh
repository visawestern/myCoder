#!/bin/sh
# Run as root through SSH on the Linux target, BEFORE changing access.
# arm /root/restore.sh | status ID | confirm ID --verified
# Prepare and test the site-specific Bash restore script and backups first.
# A transient timer survives SSH disconnects, not a reboot. Never reboot while armed.
set -eu
umask 077
exec /usr/bin/python3 -I -S - "$@" <<'PY'
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import time

BASE = Path("/run/mycoder-ssh-rollback")
PROC = Path("/proc")
OWNER = 0
PYTHON = "/usr/bin/python3"
RUN = "/usr/bin/systemd-run"
CTL = "/usr/bin/systemctl"
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C"}
SECONDS = 1200

# The timer owns a private, self-contained copy. It never calls back to the
# SSH client or reads a restore script from an editable project checkout.
RUNNER = r'''
import fcntl, os, subprocess, sys
from pathlib import Path
os.umask(0o077)
os.chdir(Path(__file__).parent)
lock = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
fcntl.flock(lock, fcntl.LOCK_EX)
if not Path("armed").exists():
    sys.exit(0)
os.rename("armed", "running")
os.close(lock)
try:
    result = subprocess.run(["/bin/bash", "--noprofile", "--norc", "restore.sh"],
                            env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C"})
    result.check_returncode()
except BaseException:
    os.rename("running", "failed")
    raise
os.rename("running", "restored")
os.unlink("restore.sh")
'''


def require(ok, why):
    if not ok:
        raise ValueError(why)


def private_dir(path):
    info = path.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == OWNER and
            stat.S_IMODE(info.st_mode) == 0o700, "insecure state directory")


def session():
    fields = os.environ.get("SSH_CONNECTION", "").split()
    require(len(fields) == 4, "SSH_CONNECTION required (preserve it when using sudo)")
    client, port, host, service = fields
    require(0 < int(port) <= 65535 and 0 < int(service) <= 65535, "invalid SSH ports")
    return [str(ipaddress.ip_address(client)), int(port), str(ipaddress.ip_address(host)), int(service)]


def login_start():
    # Verify an actual sshd ancestor, including OpenSSH's split session process.
    # /proc/<pid>/stat field 22 is the process start in ticks since boot.
    pid = os.getpid()
    for _ in range(64):
        if pid <= 1:
            break
        name, _, tail = (PROC / str(pid) / "stat").read_text().rpartition(") ")
        fields = tail.split()
        if name.partition("(")[2] in ("sshd", "sshd-session"):
            return int(fields[19]) / os.sysconf("SC_CLK_TCK")
        pid = int(fields[1])
    raise ValueError("an SSH login is required")


def run(*args):
    return subprocess.run(args, check=True, timeout=12, env=ENV, cwd="/",
                          stdout=subprocess.PIPE, text=True).stdout


def waiting(timer):
    props = run(CTL, "show", "--property=ActiveState,SubState", timer).splitlines()
    require("ActiveState=active" in props and "SubState=waiting" in props,
            "timer is not active and waiting")


def copy_script(source, destination):
    require(os.path.isabs(source), "use an absolute restore script path")
    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as script:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and info.st_uid == OWNER and
                info.st_nlink == 1 and not info.st_mode & 0o022,
                "restore script must be a protected root-owned regular file")
        body = script.read(1048577)
        require(0 < len(body) <= 1048576 and body.strip() and b"\0" not in body,
                "empty, oversized or binary restore script")
    destination.write_bytes(body)
    run("/bin/bash", "--noprofile", "--norc", "-n", str(destination))


def arm(source):
    origin = session()
    login_start()
    BASE.mkdir(mode=0o700, exist_ok=True)
    private_dir(BASE)
    key = secrets.token_hex(16)
    folder = BASE / key
    folder.mkdir(mode=0o700)
    copy_script(source, folder / "restore.sh")
    (folder / "runner.py").write_text(RUNNER)
    unit = "mycoder-ssh-rollback-" + key
    deadline = time.monotonic() + SECONDS
    lock = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    try:
        # The same lock is used by the timer runner. It cannot observe an
        # unfinished publication, even if this process is delayed at expiry.
        fcntl.flock(lock, fcntl.LOCK_EX)
        run(RUN, "--unit=" + unit, "--on-active=20min", "--timer-property=AccuracySec=1s",
            "--", PYTHON, "-I", "-S", str(folder / "runner.py"))
        waiting(unit + ".timer")
        require(time.monotonic() < deadline, "deadline expired before arming")
        # Publish the trigger last. A failed preflight must never trigger a
        # restoration of a configuration that the caller has not yet changed.
        metadata = {"origin": origin, "deadline": deadline,
                    "ready": float((PROC / "uptime").read_text().split()[0])}
        (folder / "pending").write_text(json.dumps(metadata))
        require(time.monotonic() < deadline, "deadline expired before publication")
        os.rename(folder / "pending", folder / "armed")
    finally:
        os.close(lock)
    print("ARMED id=" + key + " timer=" + unit + ".timer timeout=1200s")


def inspect(key, confirm):
    require(re.fullmatch("[0-9a-f]{32}", key), "invalid ID")
    folder = BASE / key
    private_dir(BASE)
    private_dir(folder)
    timer = "mycoder-ssh-rollback-" + key + ".timer"
    lock = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    fcntl.flock(lock, fcntl.LOCK_EX)
    if not (folder / "armed").exists():
        state = next((s for s in ("running", "restored", "failed", "confirmed")
                      if (folder / s).exists()), "unknown")
        require(not confirm, "cannot confirm a " + state + " rollback")
        print(state.upper() + " id=" + key)
        return int(state in ("failed", "unknown"))
    info = json.loads((folder / "armed").read_text())
    if confirm:
        require(session() != info["origin"] and login_start() > info["ready"],
                "open a NEW independent SSH connection after arming, without multiplexing")
    waiting(timer)
    remaining = info["deadline"] - time.monotonic()
    require(remaining > 0, "deadline expired, leave rollback in place")
    if not confirm:
        print("ARMED id=" + key + " remaining=" + str(int(remaining)) + "s")
        return 0
    # Serialize disarming with the runner. Its timer is deliberately left
    # scheduled: on expiry the runner sees no armed marker and exits.
    # A failed systemctl stop acknowledgement cannot strand an armed marker
    # with a timer that has already stopped.
    os.rename(folder / "armed", folder / "confirmed")
    if time.monotonic() >= info["deadline"]:
        os.rename(folder / "confirmed", folder / "armed")
        raise ValueError("deadline expired during confirmation")
    os.close(lock)
    (folder / "restore.sh").unlink()
    print("CONFIRMED id=" + key)
    return 0


try:
    require(os.geteuid() == OWNER, "root required")
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "arm":
        arm(args[1])
    elif len(args) == 2 and args[0] == "status":
        sys.exit(inspect(args[1], False))
    elif len(args) == 3 and args[0] == "confirm" and args[2] == "--verified":
        sys.exit(inspect(args[1], True))
    else:
        raise ValueError("usage: arm /root/restore.sh | status ID | confirm ID --verified")
except (ValueError, OSError, KeyError, IndexError, subprocess.SubprocessError) as exc:
    sys.exit("SSH rollback: " + str(exc))
PY
