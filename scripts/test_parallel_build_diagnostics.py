#!/usr/bin/env python3
"""Exercise the exact test-build shell block with a fake Swift executable."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


DRIVER = Path(__file__).with_name("test-parallel.sh")
BUILD = DRIVER.read_text(encoding="utf-8").split(
    'if [ "${SKIP_BUILD:-0}" != "1" ]; then\n', 1
)[1].split('\nfi\n\necho "━━━ Список тестов"', 1)[0]
SWIFT_MOCK = """#!/bin/bash
test "$*" = "build --build-tests" || exit 99
printf 'called\\n' > "$MOCK_CALLED"
cat "$MOCK_LOG"
exit "$MOCK_STATUS"
"""


class ParallelBuildDiagnosticsTests(unittest.TestCase):
    def build(self, lines, status, save_log=True, skip=False):
        with tempfile.TemporaryDirectory(prefix="mycoder [progress] ") as directory:
            root = Path(directory)
            source_log = root / "mock.log"
            contents = "\n".join(lines).replace("@ROOT@", str(root)) + "\n"
            source_log.write_text(contents, encoding="utf-8")
            out = root / "out"
            if save_log:
                out.mkdir()
            swift = root / "swift"
            swift.write_text(SWIFT_MOCK, encoding="utf-8")
            swift.chmod(0o755)
            called = root / "called"
            env = {
                **os.environ,
                "PATH": str(root) + os.pathsep + os.environ["PATH"],
                "OUT": str(out), "ROOT": str(root), "MOCK_LOG": str(source_log),
                "MOCK_STATUS": str(status), "MOCK_CALLED": str(called),
                "SKIP_BUILD": "1" if skip else "0",
            }
            result = subprocess.run(
                ["bash", "-c", "set -uo pipefail\n" +
                 'if [ "${SKIP_BUILD:-0}" != "1" ]; then\n' + BUILD + "\nfi"],
                cwd=root, env=env, text=True, capture_output=True, timeout=10,
            )
            log_path = out / "build.log"
            if save_log and not skip:
                self.assertEqual(log_path.read_bytes(), contents.encode("utf-8"))
            return result, called.exists()

    def test_early_source_error_is_visible_even_after_late_swift_progress(self):
        early = "@ROOT@/myCoder/Tests/Fixture.swift:61:35: error: fixture compiler diagnostic"
        progress = [f"[{i}/12] Compiling Fixture Later{i}.swift" for i in range(1, 11)]
        result, started = self.build([early, early, *progress], status=42)
        self.assertTrue(started)
        self.assertEqual(result.returncode, 1)
        self.assertIn("myCoder/Tests/Fixture.swift:61:35: error: fixture compiler diagnostic", result.stderr)
        self.assertEqual(result.stderr.count("fixture compiler diagnostic"), 1)
        excerpt = next(line for line in result.stderr.splitlines() if "fixture compiler diagnostic" in line)
        self.assertEqual(excerpt, "  myCoder/Tests/Fixture.swift:61:35: error: fixture compiler diagnostic")
        self.assertIn("[10/12] Compiling Fixture Later10.swift", result.stdout)

    def test_excerpt_is_bounded_and_only_contains_project_swift_diagnostics(self):
        source_errors = [f"myCoder/Tests/Fixture.swift:{i}:9: error: {'x' * 500}" for i in range(1, 13)]
        result, _ = self.build([
            "/unrelated/Outside.swift:1:2: error: outside source diagnostic from Compiling",
            "@ROOT@/Package.swift:7:4: error: manifest diagnostic",
            *source_errors, "[99/99] Compiling Fixture Last.swift",
        ], status=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Package.swift:7:4: error: manifest diagnostic", result.stderr)
        shown = [line for line in result.stderr.splitlines() if ": error: " in line]
        self.assertEqual(len(shown), 8)
        self.assertLessEqual(max(map(len, shown)), 322)
        self.assertNotIn("outside source diagnostic", result.stdout + result.stderr)

    def test_failure_without_source_locations_references_complete_log(self):
        result, _ = self.build(["error: dependency detail remains in the complete log"], status=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("build.log", result.stderr)
        self.assertNotIn("dependency detail", result.stdout + result.stderr)

    def test_success_and_skip_do_not_emit_failure_diagnostics(self):
        for skip in (False, True):
            with self.subTest(skip=skip):
                result, started = self.build(["[1/2] Compiling Fixture A.swift", "Build complete!"], 0, skip=skip)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(started, not skip)
                self.assertEqual(result.stderr, "")

    def test_log_write_failure_is_not_an_accepted_build(self):
        result, _ = self.build(["Build complete!"], status=0, save_log=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("build.log", result.stderr)


if __name__ == "__main__":
    unittest.main()
