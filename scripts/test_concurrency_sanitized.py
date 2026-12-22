"""Offline checks for the actual sanitizer entry point and xUnit verifier."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from textwrap import dedent
import unittest
from xml.etree import ElementTree as ET

import verify_concurrency_sanitized as verifier


ROOT = Path(__file__).resolve().parent
FAKE_MODULE = dedent("""\
    #!/usr/bin/env python3
    import json
    import os
    import sys
    from pathlib import Path
    from xml.etree import ElementTree as ET
    from verify_concurrency_sanitized import REQUIRED

    target, *arguments = sys.argv[1:]
    trace = Path(os.environ["FIXTURE_TRACE"])
    with trace.open("a", encoding="utf-8") as out:
        out.write(json.dumps([target, arguments, os.environ["TSAN_OPTIONS"],
            os.environ["MYCODER_LIVE_TESTS"], os.environ["MIMO_TEST_MODE"],
            os.environ["GIT_ALLOW_PROTOCOL"], "MCP_TEST_LOG" in os.environ]) + "\\n")
    path = Path(arguments[arguments.index("--xunit-output") + 1])
    mode = os.environ["FIXTURE_MODE"] if target == "MyCoderServicesTests" else "clean"

    cases = [(suite, name) for suite, names in REQUIRED[target].items() for name in sorted(names)]
    if mode == "missing-quota":
        cases = [item for item in cases if item[0] != "QuotaGateStressTests"]
    root = ET.Element("testsuites")
    record = ET.SubElement(root, "testsuite", name="TestResults", tests=str(len(cases)),
                           errors="0", failures="0", skipped="0")
    for suite, name in cases:
        ET.SubElement(record, "testcase", classname=f"{target}.{suite}", name=name, time="0.003")
    if mode != "missing-report":
        ET.ElementTree(root).write(path, encoding="utf-8")
    # A success-style stdout summary alone must never count as a receipt.
    print(f"Test run with {len(cases)} tests in {len(REQUIRED[target])} suites passed")
    if mode == "warning":
        print("WARNING: ThreadSanitizer: synthetic test diagnostic")
    if mode == "nonzero":
        sys.exit(66)
    """)


class ConcurrencySanitizedRunnerTests(unittest.TestCase):
    def run_fixture(self, mode):
        with tempfile.TemporaryDirectory(prefix="mycoder-tsan-fixture-") as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            for name in ("test-concurrency-sanitized.sh", "verify_concurrency_sanitized.py"):
                shutil.copy2(ROOT / name, scripts / name)
            fake = scripts / "test-module.sh"
            fake.write_text(FAKE_MODULE, encoding="utf-8")
            fake.chmod(0o755)
            uname = root / "uname"
            uname.write_text("#!/bin/sh\nprintf 'Darwin\\n'\n", encoding="utf-8")
            uname.chmod(0o755)
            trace = root / "trace.jsonl"
            environment = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", TMPDIR=f"{root}/",
                               FIXTURE_MODE=mode, FIXTURE_TRACE=str(trace),
                               TSAN_OPTIONS="suppressions=unwanted", MCP_TEST_LOG="inherited",
                               GIT_ALLOW_PROTOCOL="unwanted", MYCODER_LIVE_TESTS="1")
            result = subprocess.run(
                ["/bin/bash", str(scripts / "test-concurrency-sanitized.sh")], cwd=root,
                env=environment, capture_output=True, text=True, timeout=15,
            )
            return result, [json.loads(line) for line in trace.read_text().splitlines()]

    def test_runs_exact_targets_offline_with_clean_sanitizer_and_fixture_environment(self):
        result, trace = self.run_fixture("clean")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([item[0] for item in trace], list(verifier.REQUIRED))
        for target, arguments, options, live, local, protocols, inherited_stdio in trace:
            self.assertEqual(arguments[:5],
                             ["--sanitize=thread", "--jobs", "2", "--disable-xctest", "--no-parallel"])
            self.assertEqual(arguments[5:8],
                             ["--filter", "|".join(verifier.REQUIRED[target]), "--xunit-output"])
            self.assertEqual(len(arguments), 9)
            self.assertEqual((options, live, local, protocols, inherited_stdio),
                             ("halt_on_error=1:exitcode=66", "0", "1", "", False))
        self.assertIn("All four ThreadSanitizer target runs passed.", result.stdout)

    def test_large_stdio_suite_cannot_hide_missing_quota_stress(self):
        result, trace = self.run_fixture("missing-quota")
        self.assertEqual(len(trace), 4)
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing tests: QuotaGateStressTests/exactlyLimitPasses()", result.stderr)

    def test_runner_crash_missing_receipt_and_sanitizer_warning_each_fail(self):
        for mode in ("nonzero", "missing-report", "warning"):
            with self.subTest(mode=mode):
                result, trace = self.run_fixture(mode)
                self.assertEqual(len(trace), 4)
                self.assertEqual(result.returncode, 1)
                self.assertIn("ThreadSanitizer suites failed: MyCoderServicesTests", result.stderr)
                self.assertNotIn("All four ThreadSanitizer target runs passed.", result.stdout)


class ConcurrencySanitizedReceiptTests(unittest.TestCase):
    def verify(self, edit):
        target = "MyCoderServicesLoggingTests"
        root = ET.Element("testsuites")
        result = ET.SubElement(root, "testsuite", name="TestResults", failures="0", errors="0",
                               skipped="0", tests="2")
        for name in ("generationLogKeepsEveryEntry()", "consoleFileKeepsEveryLine()"):
            ET.SubElement(result, "testcase", classname=target + ".LoggingConcurrencyStressTests",
                          name=name, time="0.003")
        edit(result)
        with tempfile.TemporaryDirectory(prefix="mycoder-tsan-xml-") as temp:
            report = Path(temp) / "receipt.xml"
            ET.ElementTree(root).write(report)
            return verifier.checked_test_ids(target, report)

    def test_genuine_receipt_shape(self):
        self.assertEqual(len(self.verify(lambda result: None)), 2)

    def test_rejects_skipped_wrong_duplicate_and_invalid_time(self):
        changes = {
            "skipped": lambda result: ET.SubElement(result[0], "skipped"),
            "foreign": lambda result: result[0].set("classname", "MyCoderServicesTests.Unrelated"),
            "duplicate": lambda result: result[0].set("name", result[1].get("name")),
            "nonfinite": lambda result: result[0].set("time", "NaN"),
            "wrong total": lambda result: result.set("tests", "3"),
        }
        for name, edit in changes.items():
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.verify(edit)


if __name__ == "__main__":
    unittest.main()
