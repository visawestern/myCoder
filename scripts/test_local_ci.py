"""Exercise local gate orchestration with fake build tools and disposable Git fixtures."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import local_native_gate


# Shape emitted by the shard runner after its receipt verification.
FRESH_PARALLEL_REPORT = """Порций: 2, не взято: 0, общее время 10 с
Загрузка процессов: 40% (занятость каждого: 1:4с)
Упавших и зависших нет.

Самые долгие порции (с, номер, тестов):
        4 с  порция 0001  (2 тестов)
        2 с  порция 0002  (1 тестов)
Самые медленные тесты (у @MainActor-тестов время включает очередь к главному потоку процесса):
        4.00 с  ExampleTest
"""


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
if [ "$OTHER_REPORT" != absent ]; then
    printf '%s' "$OTHER_REPORT" >logs/test-parallel/summary.txt
fi
printf '%s' "$OWN_REPORT"
exit "$PARALLEL_RESULT"
""")
        self.stub("scripts/diff-coverage.sh", """
if [ "$1" = --verify-checkout ]; then exit 0; fi
echo "threshold=$THRESHOLD"
exit "$COVERAGE_RESULT"
""")

    def stub(self, name, script):
        file = self.root / name
        file.write_text("#!/bin/sh\n" + script + "\n")
        file.chmod(0o700)

    def run_gate(self, **options):
        env = dict(HOME=str(self.root), PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                   COVERAGE_RESULT="0", THRESHOLD="1", PARALLEL_RESULT="0",
                   OWN_REPORT=FRESH_PARALLEL_REPORT, OTHER_REPORT=FRESH_PARALLEL_REPORT)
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

    def assert_coverage_not_run(self, result, failed_stage):
        self.assertNotEqual(result.returncode, 0)
        stages = self.report("stages.txt").splitlines()
        self.assertIn(f"{failed_stage} FAIL", stages)
        self.assertIn("coverage NOT RUN", stages)
        self.assertNotIn("coverage PASS", stages)
        self.assertNotIn("coverage FAIL", stages)
        self.assertIn("an earlier required local check failed; no coverage was measured",
                      self.report("diff-coverage.txt"))
        self.assertIn("FAILED", self.report("result.txt"))
        self.assertFalse(any((self.root / "Library").rglob("coverage.log")))

    def test_docs(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("not applicable", self.report("diff-coverage.txt"))

    def real_git(self, *args):
        return subprocess.check_output(
            ["git", *args], cwd=self.root, text=True,
            env=dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull),
        )

    def docs_only_checkout(self):
        # Only this fixture's fake Git is removed. Use Git through the inherited PATH.
        (self.root / "git").unlink()
        verifier = self.root / "scripts/diff-coverage.sh"
        shutil.copyfile(Path(__file__).with_name("diff-coverage.sh"), verifier)
        verifier.chmod(0o700)
        (self.root / ".gitignore").write_text("/tmp/\n/myCoder/Sources/tmp/\n/.build/\n/Library/\n/logs/\n")
        (self.root / "myCoder/Sources").mkdir(parents=True)
        (self.root / "myCoder/Sources/Model.swift").write_text("struct FixtureModel {}\n")
        (self.root / "README.md").write_text("base\n")
        self.real_git("init", "-q")
        self.real_git("add", ".")
        self.real_git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                      "commit", "-qm", "base")
        (self.root / "README.md").write_text("docs only\n")
        self.real_git("add", "README.md")
        self.real_git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                      "commit", "-qm", "docs only")
        self.assertEqual(self.real_git("diff", "--name-only", "HEAD^", "HEAD"), "README.md\n")

    def write_ignored_swift(self, path):
        source = self.root / path
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_text("struct LocalOnlyFixture {}\n")
        self.assertEqual(self.real_git("check-ignore", path).strip(), path)
        self.assertEqual(self.real_git("status", "--porcelain", "--untracked-files=all"), "")

    def test_docs_only_real_checkout_runs_normal_tests_but_not_coverage(self):
        self.docs_only_checkout()
        self.write_ignored_swift(".build/debug/Generated.swift")
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("build PASS", self.report("stages.txt"))
        self.assertIn("native PASS", self.report("stages.txt"))
        self.assertIn("parallel PASS", self.report("stages.txt"))
        self.assertIn("not applicable", self.report("diff-coverage.txt"))
        self.assertFalse(any((self.root / "Library").rglob("coverage.log")))
        target = self.real_git("rev-parse", "HEAD").strip()
        self.assertEqual(self.report("result.txt"), f"PASS {target}\n")
        self.assertFalse((self.root / ".git/mycoder-diff-coverage.lock").exists())

    def test_deletion_only_preserves_tests_and_records_coverage_na(self):
        self.docs_only_checkout()
        shutil.copyfile(Path(__file__).with_name("diff_coverage.py"),
                        self.root / "scripts/diff_coverage.py")
        # Stub only non-coverage Python stages; execute the real patch parser
        # in the coverage wrapper. The sentinels detect an expensive probe.
        python = shutil.which("python3")
        self.stub("python3", f"""
if [ "$1" = -B ] && [ "$(basename "$2")" = diff_coverage.py ]; then
    exec "{python}" "$@"
fi
exit 0
""")
        self.stub("swift", """
if [ "$1" = test ]; then
    echo "Unexpected coverage probe" >&2
    exit 71
fi
""")
        self.real_git("add", "scripts/diff_coverage.py", "python3", "swift")
        self.real_git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                      "commit", "-qm", "configure fixture")
        (self.root / "myCoder/Sources/Model.swift").unlink()
        self.real_git("add", "-u", "myCoder/Sources/Model.swift")
        self.real_git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                      "commit", "-qm", "deletion only")
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        stages = self.report("stages.txt").splitlines()
        self.assertIn("build PASS", stages)
        self.assertIn("native PASS", stages)
        self.assertIn("parallel PASS", stages)
        self.assertIn("changed-lint PASS", stages)
        self.assertIn("coverage N/A", stages)
        self.assertNotIn("coverage PASS", stages)
        self.assertIn("no eligible added Swift lines", self.report("diff-coverage.txt"))

    def test_docs_only_rejects_ignored_swift_before_creating_reports(self):
        self.docs_only_checkout()
        self.write_ignored_swift("myCoder/Sources/tmp/Local.swift")
        result = self.run_gate()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("игнорируемые файлы Swift", result.stderr)
        self.assertNotIn("Running build", result.stdout)
        self.assertFalse((self.root / "Library").exists())

    def test_docs_only_rechecks_swift_inputs_immediately_before_build(self):
        self.stub("swift", """
if [ "$1" = --version ]; then
    mkdir -p myCoder/Sources/tmp
    printf 'struct LocalFixture {}\\n' >myCoder/Sources/tmp/Local.swift
fi
""")
        self.docs_only_checkout()
        result = self.run_gate()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("игнорируемые файлы Swift", result.stderr)
        self.assertNotIn("Running build", result.stdout)
        self.assertFalse(any((self.root / "Library").rglob("result.txt")))

    def test_docs_only_rechecks_swift_inputs_after_build_before_native_tests(self):
        self.stub("swift", """
if [ "$1" = build ]; then
    mkdir -p myCoder/Sources/tmp
    printf 'struct LocalFixture {}\\n' >myCoder/Sources/tmp/Local.swift
fi
""")
        self.docs_only_checkout()
        result = self.run_gate()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("игнорируемые файлы Swift", result.stderr)
        self.assertIn("Running build", result.stdout)
        self.assertNotIn("Running native", result.stdout)
        self.assertFalse(any((self.root / "Library").rglob("result.txt")))

    def test_dirty_checkout(self):
        self.assertNotEqual(self.run_gate(DIRTY=" M Package.swift").returncode, 0)
        self.assertFalse((self.root / "Library").exists())

    def test_warning_fails_build_stage(self):
        prior = self.root / "old-receipt.json"
        prior.write_text("untouched prior coverage receipt")
        self.stub("scripts/diff-coverage.sh",
                  'if [ "$1" = --verify-checkout ]; then exit 0; fi; '
                  'echo "coverage ran" > "$HOME/old-receipt.json"; exit 0')
        result = self.run_gate(CHANGED="A.swift", DIAGNOSTIC="warning: test")
        self.assert_coverage_not_run(result, "build")
        self.assertNotIn("native PASS", self.report("stages.txt"))
        self.assertIn("warning: test", self.report("build.log"))
        self.assertEqual(prior.read_text(), "untouched prior coverage receipt")

    def test_ordinary_local_ci_strips_inherited_native_series_selector(self):
        # The series runner refuses SKIP_BUILD with a private attempt selector.
        # Reproduce that preflight without building or running any native test.
        self.stub("scripts/test-parallel.sh", """
if [ "${SKIP_BUILD:-0}" = 1 ] && [ -n "${MYCODER_NATIVE_SERIES_ATTEMPT:-}" ]; then
    echo "fixture: native series selector cannot be used with SKIP_BUILD"
    exit 1
fi
printf '%s' "$OWN_REPORT"
""")
        result = self.run_gate(MYCODER_NATIVE_SERIES_ATTEMPT="0123456789abcdef0123456789abcdef/attempt-01")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("parallel PASS", self.report("stages.txt"))
        self.assertEqual(self.report("parallel-summary.txt"), FRESH_PARALLEL_REPORT)

    def test_parallel_summary_belongs_to_this_run_not_canonical_file(self):
        other = FRESH_PARALLEL_REPORT.replace("2, не взято", "8, не взято")
        result = self.run_gate(OTHER_REPORT=other)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.report("parallel-summary.txt"), FRESH_PARALLEL_REPORT)
        self.assertEqual((self.root / "logs/test-parallel/summary.txt").read_text(), other)

    def test_missing_canonical_file_does_not_erase_completed_report(self):
        result = self.run_gate(OTHER_REPORT="absent")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.report("parallel-summary.txt"), FRESH_PARALLEL_REPORT)
        self.assertFalse((self.root / "logs/test-parallel/summary.txt").exists())

    def test_exit_zero_without_fresh_parallel_report_fails_closed(self):
        result = self.run_gate(CHANGED="A.swift", OWN_REPORT="Начало прогона\n")
        self.assert_coverage_not_run(result, "parallel")
        self.assertFalse(any((self.root / "Library").rglob("parallel-summary.txt")))

    def test_duplicate_parallel_report_fails_closed(self):
        result = self.run_gate(OWN_REPORT=FRESH_PARALLEL_REPORT * 2)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("parallel FAIL", self.report("stages.txt"))
        self.assertFalse(any((self.root / "Library").rglob("parallel-summary.txt")))

    def test_parallel_success_header_requires_a_completed_report(self):
        header = FRESH_PARALLEL_REPORT.split("Самые медленные тесты", 1)[0]
        result = self.run_gate(OWN_REPORT=header)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("parallel FAIL", self.report("stages.txt"))
        self.assertIn("FAILED", self.report("result.txt"))

    def test_parallel_portion_rows_must_match_the_summary_header(self):
        row1 = "        4 с  порция 0001  (2 тестов)\n"
        row2 = "        2 с  порция 0002  (1 тестов)\n"
        for damaged in (
            FRESH_PARALLEL_REPORT.replace(row1 + row2, ""),
            FRESH_PARALLEL_REPORT.replace(row2, ""),
            FRESH_PARALLEL_REPORT.replace("порция 0002", "порция 0001"),
            FRESH_PARALLEL_REPORT.replace("порция 0002", "порция 0003"),
            FRESH_PARALLEL_REPORT.replace("(1 тестов)", "(0 тестов)"),
            FRESH_PARALLEL_REPORT.replace("Самые медленные тесты (", "Самые медленные тесты (неполный "),
        ):
            with self.subTest(report=damaged):
                result = self.run_gate(OWN_REPORT=damaged)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("parallel FAIL", self.report("stages.txt"))
                self.assertFalse(any((self.root / "Library").rglob("parallel-summary.txt")))

    def test_parallel_portion_listing_is_capped_at_eight_empty_slow_list_allowed(self):
        head, rest = FRESH_PARALLEL_REPORT.split("        4 с", 1)
        slow_header = "Самые медленные тесты" + rest.split("Самые медленные тесты", 1)[1].splitlines()[0]
        portions = "".join(f"        1 с  порция {i:04d}  (1 тестов)\n" for i in range(1, 9))
        report = head.replace("Порций: 2", "Порций: 12") + portions + slow_header + "\n"
        self.assertEqual(self.run_gate(OWN_REPORT=report).returncode, 0)
        self.assertEqual(self.report("parallel-summary.txt"), report)

    def test_parallel_failure_cannot_archive_success_shaped_stdout(self):
        result = self.run_gate(CHANGED="A.swift", PARALLEL_RESULT="1")
        self.assert_coverage_not_run(result, "parallel")
        self.assertEqual(self.report("parallel.log"), FRESH_PARALLEL_REPORT)
        self.assertFalse(any((self.root / "Library").rglob("parallel-summary.txt")))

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
