#!/usr/bin/env python3
"""Offline SwiftPM validation must report the probe verdict, not the cleanup verdict."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


OFFLINE_PROBE = Path(__file__).with_name("verify-offline-swiftpm.sh")
FAKE_SWIFT = r"""#!/usr/bin/env python3
import json
import os
from pathlib import Path
import subprocess
import sys

assert os.environ["GIT_ALLOW_PROTOCOL"] == ""
home = Path(os.environ["HOME"])
assert os.environ["CFFIXED_USER_HOME"] == str(home)
assert Path(os.environ["XDG_CACHE_HOME"]).parent == home.parent
args = sys.argv[1:]
assert args[:4] == ["package", "--disable-sandbox", "--disable-dependency-cache", "--scratch-path"]
assert Path(args[4]).parent == home.parent
mode = os.environ["PROBE_MODE"]
if args[5] == "resolve":
    if mode == "failed-resolve":
        sys.exit(29)
    if mode == "unexpected-git":
        # The fixture git wrapper must intercept this before any Git or network access.
        check = subprocess.run(["git", "fetch"], check=False)
        assert check.returncode == 97
    sys.exit(0)
assert args[5:] == ["show-dependencies", "--format", "json"]
dependency = {
    "identity": "sqlite.swift" if mode != "wrong-graph" else "different-package",
    "path": str(Path("vendor/SQLite.swift").resolve()),
    "dependencies": [],
}
print(json.dumps({"dependencies": [dependency]}))
"""

FAKE_RM = r"""#!/usr/bin/env python3
import json
import os
from pathlib import Path
import shutil
import sys

args = sys.argv[1:]
Path(os.environ["REMOVE_TRACE"]).write_text(json.dumps(args))
if os.environ["FIXTURE_CLEANUP_FAIL"] == "1":
    print("simulated read-only toolchain", file=sys.stderr)
    sys.exit(1)
root = Path(args[-1])
assert root.parent == Path(os.environ["TMPDIR"]) and root.name.startswith("mycoder-offline-spm.")
shutil.rmtree(root)
"""


class VerifyOfflineSwiftPMTests(unittest.TestCase):
    def run_probe(self, platform, mode="ok", cleanup_fails=False):
        with tempfile.TemporaryDirectory(prefix="mycoder offline probe ") as directory:
            root = Path(directory)
            bin_dir = root / "fake_bin"
            bin_dir.mkdir()
            for name, code in (("swift", FAKE_SWIFT), ("rm", FAKE_RM),
                               ("uname", f"#!/bin/sh\nprintf '%s\\n' {platform}\n")):
                tool = bin_dir / name
                tool.write_text(code, encoding="utf-8")
                tool.chmod(0o755)
            scripts = root / "checkout" / "scripts"
            scripts.mkdir(parents=True)
            script = scripts / OFFLINE_PROBE.name
            shutil.copyfile(OFFLINE_PROBE, script)
            env = os.environ.copy()
            env.update({
                "PATH": str(bin_dir) + os.pathsep + env["PATH"],
                "TMPDIR": str(root),
                "PROBE_MODE": mode,
                "FIXTURE_CLEANUP_FAIL": "1" if cleanup_fails else "0",
                "REMOVE_TRACE": str(root / "remove.json"),
            })
            result = subprocess.run(["bash", str(script)], env=env, capture_output=True,
                                    text=True, timeout=15, check=False)
            arguments = json.loads((root / "remove.json").read_text(encoding="utf-8"))
            scratch = Path(arguments[-1])
            self.assertEqual(scratch.exists(), cleanup_fails)
            return result, arguments[:-1]

    def test_success_with_read_only_macos_toolchain(self):
        result, args = self.run_probe("Darwin", cleanup_fails=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(args, ["-rf", "-x", "--"])
        self.assertIn("only the local SQLite.swift package", result.stdout)
        self.assertIn("could not completely clean SwiftPM probe scratch", result.stderr)

    def test_linux_uses_a_filesystem_boundary_and_removes_scratch(self):
        result, args = self.run_probe("Linux")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(args, ["-rf", "--one-file-system", "--"])
        self.assertEqual(result.stderr, "")

    def test_preserves_resolve_failure_even_if_cleanup_also_fails(self):
        result, _ = self.run_probe("Darwin", mode="failed-resolve", cleanup_fails=True)
        self.assertEqual(result.returncode, 29, result.stderr)
        self.assertNotIn("only the local SQLite.swift package", result.stdout)
        self.assertIn("could not completely clean SwiftPM probe scratch", result.stderr)

    def test_unexpected_git_or_wrong_graph_still_fails(self):
        for mode, diagnosis in (
            ("unexpected-git", "Unexpected SwiftPM Git invocation"),
            ("wrong-graph", "SwiftPM dependency graph differs"),
        ):
            with self.subTest(mode=mode):
                result, _ = self.run_probe("Darwin", mode=mode, cleanup_fails=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnosis, result.stderr)
                self.assertNotIn("only the local SQLite.swift package", result.stdout)


if __name__ == "__main__":
    unittest.main()
