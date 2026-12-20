#!/usr/bin/env python3
"""Exercise the real test-parallel report without launching any workers."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


DRIVER = Path(__file__).with_name("test-parallel.sh")
SUMMARY = DRIVER.read_text(encoding="utf-8").split(
    "python3 - \"$OUT\" \"$SHARDS\" \"$wall\" <<'PY'\n", 1
)[1].split("\nPY\n", 1)[0]


class ParallelTestSummaryTests(unittest.TestCase):
    def summarize(self, log, code=0, count=2):
        with tempfile.TemporaryDirectory(prefix="mycoder-parallel-summary-") as directory:
            root = Path(directory)
            (root / "queue").mkdir()
            (root / "chunk-0001.count").write_text(str(count), encoding="utf-8")
            (root / "chunk-0001.exit").write_text(str(code), encoding="utf-8")
            (root / "chunk-0001.time").write_text("1 1000 1001", encoding="utf-8")
            (root / "chunk-0001.log").write_text(log, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-B", "-c", SUMMARY, directory, "1", "1"],
                capture_output=True, text=True, timeout=10,
            )
            self.assertEqual((root / "summary.txt").read_text(encoding="utf-8"), result.stdout)
            return result

    def test_zero_exit_does_not_hide_an_unfinished_swift_test(self):
        result = self.summarize(
            "◇ Test run started.\n"
            "◇ Test first() started.\n"
            "◇ Test second() started.\n"
            "✔ Test first() passed after 0.001 seconds.\n"
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("не закончился: second()", result.stdout)
        self.assertNotIn("не закончился: run\n", result.stdout)

    def test_a_run_banner_is_not_a_started_test(self):
        result = self.summarize("◇ Test run started.\n", count=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("ни один тест не запущен", result.stdout)

    def test_each_start_requires_an_end_even_for_duplicate_display_names(self):
        result = self.summarize(
            '◇ Test "same" started.\n'
            '◇ Test "same" started.\n'
            '✔ Test "same" passed after 0.003 seconds.\n'
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.count('не закончился: "same"'), 1)

    def test_completed_swift_tests_and_explicit_skips_remain_successful(self):
        result = self.summarize(
            "◇ Test run started.\n"
            '◇ Test "contains passed in its name" started.\n'
            '✔ Test "contains passed in its name" passed after 0.004 seconds.\n'
            '↷ Test "marked skipped: a fixture" skipped: "disabled in this fixture".\n'
            "✔ Test run with 2 tests in 1 suite passed after 0.004 seconds.\n"
        )
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Упавших и зависших нет.", result.stdout)

    def test_logged_skip_without_a_start_is_a_valid_terminal_result(self):
        result = self.summarize('↷ Test "disabled" skipped.\n', count=1)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_xctest_completions_and_timeout_diagnostics(self):
        complete = (
            "Test Case '-[FixtureTests testA]' started.\n"
            "Test Case '-[FixtureTests testA]' passed (0.010 seconds).\n"
        )
        self.assertEqual(self.summarize(complete, count=1).returncode, 0)
        unfinished = complete + "Test Case '-[FixtureTests testB]' started.\n"
        ordinary = self.summarize(unfinished)
        self.assertEqual(ordinary.returncode, 1)
        self.assertIn("не закончился: -[FixtureTests testB]", ordinary.stdout)
        watchdog = self.summarize(unfinished, code=124)
        self.assertEqual(watchdog.returncode, 1)
        self.assertIn("ЗАВИСЛА (снята watchdog)", watchdog.stdout)
        self.assertIn("не закончился: -[FixtureTests testB]", watchdog.stdout)


if __name__ == "__main__":
    unittest.main()
