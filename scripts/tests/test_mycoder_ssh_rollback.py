"""Offline fixture for the server helper. Never contacts SSH or a service manager."""
import json
import os
from pathlib import Path
import shlex
import stat
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "mycoder-ssh-rollback.sh"
ORIGINAL = "192.0.2.1 50001 192.0.2.2 22"
OTHER = "192.0.2.1 50002 192.0.2.2 22"

FAKE = '''
from pathlib import Path
import json, sys
root = Path(__file__).parent
args = sys.argv[1:]
if Path(__file__).name == "systemd-run":
    (root / "job").write_text(json.dumps(args))
    if (root / "reject").exists():
        sys.exit(1)
elif args[0] == "show":
    print("ActiveState=active")
    print("SubState=" + (root / "substate").read_text())
    if (root / "expired-on-show").exists():
        (root / "clock").write_text("2300.0")
elif args[0] == "stop":
    if (root / "stop-ambiguous").exists():
        (root / "stop").write_text(json.dumps(args))
        (root / "substate").write_text("dead")
        sys.exit(1)
    if (root / "stop-error").exists():
        sys.exit(1)
    (root / "stop").write_text(json.dumps(args))
else:
    sys.exit(2)
'''


class ServerRollbackTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.base = self.root / "state"
        self.wrapper = self.root / "local.sh"
        self.source = self.root / "restore.sh"
        self.source.write_text("printf a >> restored-marker\n")
        self.source.chmod(0o600)
        for binary in ("systemd-run", "systemctl"):
            stub = self.root / binary
            stub.write_text("#!" + sys.executable + "\n" + FAKE)
            stub.chmod(0o700)
        (self.root / "substate").write_text("waiting")
        (self.root / "uptime").write_text("1000.00 0.00")
        (self.root / "clock").write_text("1000.0")
        (self.root / "42").mkdir()
        self.sshd(900)
        # Substitute fixed constants only in the temporary source. There are
        # no environment overrides for the privileged production paths.
        code = SCRIPT.read_text()
        overrides = {
            "exec /usr/bin/python3": "exec " + shlex.quote(sys.executable),
            'PYTHON = "/usr/bin/python3"': "PYTHON = " + repr(sys.executable),
            'BASE = Path("/run/mycoder-ssh-rollback")': "BASE = Path(" + repr(str(self.base)) + ")",
            'PROC = Path("/proc")': "PROC = Path(" + repr(str(self.root)) + ")",
            "pid = os.getpid()": "pid = 42",
            "OWNER = 0": "OWNER = " + str(os.geteuid()),
            'RUN = "/usr/bin/systemd-run"': "RUN = " + repr(str(self.root / "systemd-run")),
            'CTL = "/usr/bin/systemctl"': "CTL = " + repr(str(self.root / "systemctl")),
        }
        for old, new in overrides.items():
            self.assertEqual(code.count(old), 1)
            code = code.replace(old, new)
        self.assertNotIn("/usr/bin/system", code)
        # A deterministic private monotonic clock, used only in this fixture.
        self.assertGreaterEqual(code.count("time.monotonic()"), 3)
        code = code.replace("time.monotonic()", "float(Path(" + repr(str(self.root / "clock")) + ").read_text())")
        self.wrapper.write_text(code)

    def sshd(self, start, name="sshd-session"):
        fields = ["S", "1"] + ["0"] * 17 + [str(start * os.sysconf("SC_CLK_TCK"))]
        (self.root / "42" / "stat").write_text("42 (" + name + ") " + " ".join(fields))

    def invoke(self, *args, connection=ORIGINAL, success=True):
        result = subprocess.run(["/bin/sh", self.wrapper, *args], cwd=self.root,
                                env={"SSH_CONNECTION": connection}, capture_output=True,
                                text=True, timeout=15)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def arm(self):
        response = self.invoke("arm", self.source)
        self.assertRegex(response, r"^ARMED id=[0-9a-f]{32} ")
        self.key = response.split()[1][3:]
        self.folder = self.base / self.key
        self.unit = "mycoder-ssh-rollback-" + self.key
        self.job = json.loads((self.root / "job").read_text())
        self.assertEqual(self.job, ["--unit=" + self.unit, "--on-active=20min",
                                    "--timer-property=AccuracySec=1s", "--", sys.executable,
                                    "-I", "-S", str(self.folder / "runner.py")])

    def fire(self, success=True):
        # Exercise only our isolated runner with the inert test restore script.
        result = subprocess.run(self.job[4:], cwd=self.root, capture_output=True, timeout=10)
        self.assertEqual(result.returncode == 0, success, result.stderr)

    def test_timer_owns_private_snapshot_and_runs_once(self):
        self.arm()
        self.assertIn("ARMED", self.invoke("status", self.key))
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.folder / "restore.sh").stat().st_mode), 0o600)
        self.source.write_text("exit 42\n")
        self.fire()
        self.fire()
        self.assertEqual((self.folder / "restored-marker").read_text(), "a")
        self.assertIn("RESTORED", self.invoke("status", self.key))
        self.invoke("confirm", self.key, "--verified", connection=OTHER, success=False)
        self.assertFalse((self.root / "stop").exists())

    def test_new_login_and_explicit_verification_required(self):
        self.arm()
        self.invoke("confirm", self.key, "--verified", connection=OTHER, success=False)
        self.sshd(1001, "sshd")
        self.invoke("confirm", self.key, "--verified", success=False)
        self.invoke("confirm", self.key, connection=OTHER, success=False)
        self.invoke("confirm", self.key, "--verified", connection="", success=False)
        self.assertFalse((self.root / "stop").exists())
        self.assertIn("CONFIRMED", self.invoke("confirm", self.key, "--verified", connection=OTHER))
        self.assertFalse((self.root / "stop").exists())
        self.assertEqual((self.root / "substate").read_text(), "waiting")
        self.fire()
        self.assertFalse((self.folder / "restored-marker").exists())
        self.assertIn("CONFIRMED", self.invoke("status", self.key))

    def test_expired_or_started_timer_cannot_be_cancelled(self):
        self.arm()
        self.sshd(1002)
        (self.root / "substate").write_text("running")
        self.invoke("confirm", self.key, "--verified", connection=OTHER, success=False)
        (self.root / "substate").write_text("waiting")
        armed = self.folder / "armed"
        metadata = json.loads(armed.read_text())
        metadata["deadline"] = 0
        armed.write_text(json.dumps(metadata))
        self.invoke("confirm", self.key, "--verified", connection=OTHER, success=False)
        self.assertFalse((self.root / "stop").exists())
        self.fire()
        self.assertIn("RESTORED", self.invoke("status", self.key))

    def test_unverified_timer_does_not_publish_trigger(self):
        (self.root / "reject").touch()
        self.invoke("arm", self.source, success=False)
        (self.root / "reject").unlink()
        (self.root / "substate").write_text("elapsed")
        self.invoke("arm", self.source, success=False)
        self.assertFalse(list(self.base.glob("*/armed")))

    def test_bad_restore_or_context_fails_before_scheduling(self):
        self.invoke("arm", self.source, connection="", success=False)
        self.invoke("status", "../unsafe", success=False)
        self.sshd(900, "bash")
        self.invoke("arm", self.source, success=False)
        self.sshd(900)
        link = self.root / "link"
        link.symlink_to(self.source)
        self.invoke("arm", link, success=False)
        self.source.chmod(0o622)
        self.invoke("arm", self.source, success=False)
        self.source.chmod(0o600)
        self.source.write_text("if then\n")
        self.invoke("arm", self.source, success=False)
        self.assertFalse((self.root / "job").exists())

    def test_failed_restore_is_visible_and_preserved(self):
        self.source.write_text("exit 9\n")
        self.arm()
        self.fire(success=False)
        self.assertIn("FAILED", self.invoke("status", self.key, success=False))
        self.assertTrue((self.folder / "restore.sh").exists())

    def test_confirmation_has_no_stop_acknowledgement_race(self):
        self.arm()
        self.sshd(1002)
        # If stop were issued, the fake actually stops the timer but exits
        # with failure: the old helper would falsely restore only its marker.
        (self.root / "stop-ambiguous").touch()
        self.assertIn("CONFIRMED", self.invoke("confirm", self.key, "--verified", connection=OTHER))
        self.assertFalse((self.root / "stop").exists())
        self.assertEqual((self.root / "substate").read_text(), "waiting")
        self.fire()
        self.assertFalse((self.folder / "restored-marker").exists())
        self.assertIn("CONFIRMED", self.invoke("status", self.key))

    def test_arm_cannot_publish_after_deadline_during_waiting_check(self):
        (self.root / "expired-on-show").touch()
        output = self.invoke("arm", self.source, success=False)
        self.assertIn("deadline expired", output)
        self.assertFalse(list(self.base.glob("*/armed")))


if __name__ == "__main__":
    unittest.main()
