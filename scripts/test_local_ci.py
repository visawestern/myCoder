"""Exercise local gate orchestration with no SwiftPM, Git writes or app launch."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import local_native_gate


class LocalGateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        scripts = self.root / "scripts"
        scripts.mkdir()
        shutil.copyfile(Path(__file__).with_name("local-ci.sh"), scripts / "local-ci.sh")
        self.stub("git", """
case "$1" in
 rev-parse) echo sha ;;
 status) echo "${DIRTY:-}" ;;
 diff) echo "${CHANGED:-}" ;;
 *) exit 2 ;;
esac""")
        self.stub("uname", "echo Darwin")
        self.stub("python3", "exit 0")
        self.stub("swift", 'if [ "$1" = build ]; then echo "$DIAGNOSTIC"; fi')
        self.stub("scripts/verify-offline-swiftpm.sh", "exit 0")
        self.stub("scripts/test-parallel.sh", """
mkdir -p logs/test-parallel
echo passed >logs/test-parallel/summary.txt""")
        self.stub("scripts/diff-coverage.sh", """
echo "threshold=$THRESHOLD"
exit "$COVERAGE_RESULT"
""")

    def stub(self, name, script):
        file = self.root / name
        file.write_text("#!/bin/sh\n" + script + "\n")
        file.chmod(0o700)

    def run_gate(self, **options):
        env = dict(HOME=str(self.root), PATH=str(self.root) + ":/usr/bin:/bin",
                   COVERAGE_RESULT="0", THRESHOLD="1")
        env.update(options)
        return subprocess.run(["bash", "scripts/local-ci.sh"], cwd=self.root,
                              capture_output=True, env=env, text=True)

    def report(self, name):
        return next((self.root / "Library").rglob(name)).read_text()

    def test_coverage_failure_is_recorded(self):
        self.assertNotEqual(self.run_gate(CHANGED="A.swift", COVERAGE_RESULT="1").returncode, 0)
        self.assertIn("coverage FAIL", self.report("stages.txt"))
        self.assertIn("threshold=95", self.report("diff-coverage.txt"))
        self.assertIn("FAILED", self.report("result.txt"))

    def test_docs(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("not applicable", self.report("diff-coverage.txt"))

    def test_dirty_checkout(self):
        self.assertNotEqual(self.run_gate(DIRTY=" M Package.swift").returncode, 0)
        self.assertFalse((self.root / "Library").exists())

    def test_warning_fails_build_stage(self):
        self.assertNotEqual(self.run_gate(DIAGNOSTIC="warning: test").returncode, 0)
        stages = self.report("stages.txt")
        self.assertIn("build FAIL", stages)
        self.assertNotIn("native PASS", stages)

    def test_native_timeout_discards_old_xml_and_cleans_defaults(self):
        report = self.root / "focused.xml"
        report.write_text("stale")
        with patch.object(local_native_gate.subprocess, "run",
                          side_effect=[subprocess.TimeoutExpired("swift", 600), None]) as run:
            with self.assertRaises(subprocess.TimeoutExpired):
                local_native_gate.main(self.root)
            self.assertEqual(run.call_args_list[0].kwargs["timeout"], 600)
            self.assertIn("scripts/finish_test_defaults.py", run.call_args.args[0])
        self.assertFalse(report.exists())


if __name__ == "__main__":
    unittest.main()
