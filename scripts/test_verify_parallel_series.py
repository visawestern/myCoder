"""Exercise the real shard driver with local fixture Swift/watchdog commands."""
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from verify_parallel_series import (
    check_checkout, check_xml, execute_series, Incomplete, inspect_report, recheck_archive, run_driver,
)


SCRIPTS = Path(__file__).resolve().parent
SWIFT = r"""#!/usr/bin/env python3
from pathlib import Path
import os
import sys
assert os.environ["MIMO_TEST_MODE"] == "1"
assert os.environ["GIT_ALLOW_PROTOCOL"] == "file"
assert "MIMO_LIVE_TESTS" not in os.environ and "OPENAI_COMPAT_API_KEY" not in os.environ
args = sys.argv[1:]
if args == ["--version"]:
    print("Apple Swift version 6.3.3 (synthetic fixture)")
    raise SystemExit
assert "--scratch-path" in args, args
build = Path(args[args.index("--scratch-path") + 1])
assert build.parent.name == os.environ["MYCODER_NATIVE_SERIES_ATTEMPT"].split("/")[0]
if args[:2] == ["build", "--build-tests"]:
    build.mkdir(exist_ok=True)
    (build / "marker").write_text("fixture")
    print("Build complete! (0.1s)")
elif args[:3] == ["test", "list", "--skip-build"]:
    assert (build / "marker").read_text() == "fixture"
    extra = "Other" if Path(".build/changed-census").exists() else "Fixture"
    print("FixtureTests.Demo/asyncTest()/Tests/Demo.swift:42:10")
    print(f"{extra}Tests.Demo/testSync")
    if Path(".build/native-feed").exists():
        print("myCoderTests.ChatFeedBodyIsolationTests/providerConnectivityDoesNotRebuildFeed()")
else:
    raise SystemExit(f"unexpected Swift arguments: {args}")
"""
WATCHDOG = r"""#!/usr/bin/env python3
from hashlib import sha256
import os
from pathlib import Path
import sys
log = Path(os.environ["WATCHDOG_LOG"])
assert os.environ["WATCHDOG_SWEEP_ORPHANS"] == "0"
hosted = os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
assert "GITHUB_TOKEN" not in os.environ and "GITHUB_SHA" not in os.environ
assert os.environ.get("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH") == (
    "2" if hosted and "--disable-xctest" in sys.argv else None
), sys.argv
print("watchdog: orphan sweep disabled (isolated process group)")
print("watchdog: start pid=1 timeout=1800s stall=180s log=" + str(log) + " cmd: " + " ".join(sys.argv[1:]))
if Path(".build/timeout").exists():
    log.write_text("fixture test never completed\n")
    print("watchdog: TIMEOUT 1800s reached")
    raise SystemExit(124)
skip_all = Path(".build/skip-all").exists()
selector = sys.argv[sys.argv.index("--filter") + 1]
isolated = selector == r"^myCoderTests\.ChatFeedBodyIsolationTests/"
assert sys.argv.count("--no-parallel") == int(isolated), sys.argv
if isolated:
    report = Path(sys.argv[sys.argv.index("--xunit-output") + 1])
    assert len(list(report.parent.glob("chunk-*.time"))) == 2
    assert len(list(report.parent.glob("chunk-*.exit"))) == 2
    report.write_text(
        '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
        '<testcase classname="myCoderTests.ChatFeedBodyIsolationTests" '
        'name="providerConnectivityDoesNotRebuildFeed()" time="0.001"/>'
        '</testsuite></testsuites>'
    )
    log.write_text("◇ Test providerConnectivityDoesNotRebuildFeed() started.\n"
                   "✔ Test providerConnectivityDoesNotRebuildFeed() passed after 0.001 seconds.\n")
elif "--disable-xctest" in sys.argv:
    report = Path(sys.argv[sys.argv.index("--xunit-output") + 1])
    report.write_text(
        '<testsuites><testsuite name="TestResults" tests="0" skipped="1" failures="0" errors="0">'
        '<testcase classname="FixtureTests.Demo" name="asyncTest()"><skipped/></testcase>'
        '</testsuite></testsuites>' if skip_all else
        '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
        '<testcase classname="FixtureTests.Demo" name="asyncTest()" time="0.001"/>'
        '</testsuite></testsuites>'
    )
    log.write_text("↷ Test asyncTest() skipped.\n" if skip_all else
                   "◇ Test asyncTest() started.\n✔ Test asyncTest() passed after 0.001 seconds.\n")
else:
    assert "--disable-swift-testing" in sys.argv
    module = "OtherTests" if Path(".build/changed-census").exists() else "FixtureTests"
    outcome = "skipped" if skip_all else "passed"
    log.write_text(
        f"Test Case '-[{module}.Demo testSync]' started.\n"
        f"Test Case '-[{module}.Demo testSync]' {outcome} (0.001 seconds).\n"
    )
print("watchdog: child-log-sha256 " + sha256(log.read_bytes()).hexdigest())
if "--disable-xctest" in sys.argv:
    assert os.environ.get("WATCHDOG_SERIES_SWIFT_XUNIT") == "1"
    if report.exists():
        print("watchdog: child-xunit-sha256 " + sha256(report.read_bytes()).hexdigest())
else:
    assert os.environ.get("WATCHDOG_SERIES_SWIFT_XUNIT") == "0"
print("watchdog: command exited code=0 elapsed=0s")
"""


class SwiftXUnitTests(unittest.TestCase):
    def test_nested_classname_cannot_alias_a_slash(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-series-xunit-") as scratch:
            xml = Path(scratch) / "nested.xml"
            expected = ["FixtureTests.Outer/Nested/Extra/asyncTest()"]
            valid = (
                '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
                '<testcase classname="FixtureTests.Outer.Nested.Extra" name="asyncTest()" time="0.001"/>'
                '</testsuite></testsuites>'
            )
            xml.write_text(valid, encoding="utf-8")
            self.assertEqual(check_xml(xml, expected), set())
            xml.write_text(valid.replace(".Nested.Extra", ".Nested/Extra"), encoding="utf-8")
            with self.assertRaisesRegex(Incomplete, "invalid xUnit case"):
                check_xml(xml, expected)


    def test_skipped_case_cannot_have_an_end_time(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-series-xunit-") as scratch:
            xml = Path(scratch) / "skipped.xml"
            expected = ["FixtureTests.Demo/finished()", "FixtureTests.Demo/skipped()"]
            valid = (
                '<testsuites><testsuite name="TestResults" tests="1" skipped="1" failures="0" errors="0">'
                '<testcase classname="FixtureTests.Demo" name="finished()" time="0.001"/>'
                '<testcase classname="FixtureTests.Demo" name="skipped()"><skipped/></testcase>'
                '</testsuite></testsuites>'
            )
            xml.write_text(valid, encoding="utf-8")
            self.assertEqual(check_xml(xml, expected), {"FixtureTests.Demo/skipped()"})
            for duration in ("-0.001", "nan", "0.001"):
                with self.subTest(duration=duration):
                    xml.write_text(valid.replace(
                        'name="skipped()">', f'name="skipped()" time="{duration}">'), encoding="utf-8")
                    with self.assertRaisesRegex(Incomplete, "skipped xUnit case has an end time"):
                        check_xml(xml, expected)


class ParallelSeriesTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory(prefix="mycoder-series-fixture-")
        self.addCleanup(fixture.cleanup)
        self.root = Path(fixture.name).resolve()
        scripts = self.root / "scripts"
        scripts.mkdir()
        shutil.copy2(SCRIPTS / "test-parallel.sh", scripts)
        self.command_file(scripts / "test-watchdog.sh", WATCHDOG)
        (self.root / "Package.swift").write_text("// fixture\n", encoding="utf-8")
        shutil.copy2(SCRIPTS.parent / ".gitignore", self.root)
        self.git("init", "-q")
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgSign=false", "commit", "-qm", "fixture")
        self.sha = self.git("rev-parse", "HEAD")
        self.output = self.root / "logs/test-parallel"
        self.output.mkdir(parents=True)
        (self.output / "marker").write_text("canonical evidence", encoding="utf-8")
        (self.root / ".build/bin").mkdir(parents=True)
        (self.root / ".build/marker").write_text("canonical build", encoding="utf-8")
        self.command_file(self.root / ".build/bin/swift", SWIFT)
        env = patch.dict(os.environ, {"PATH": f"{self.root}/.build/bin:{os.environ['PATH']}",
                                      "SHARDS": "1", "SKIP_BUILD": "1", "PAR_IGNORE_LOCK": "1",
                                      "MIMO_LIVE_TESTS": "1", "OPENAI_COMPAT_API_KEY": "synthetic-only"})
        env.start()
        self.addCleanup(env.stop)

    @staticmethod
    def command_file(path, content):
        path.write_text(content, encoding="utf-8")
        path.chmod(0o755)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def series(self, driver=run_driver, *, sha=None, host=None):
        if host is None:
            host = lambda _root, _env: {"host_probe": "synthetic fixture, not native evidence"}
        receipt, value = execute_series(self.root, sha or self.sha, host_probe=host, driver=driver)
        self.assertEqual(json.loads(receipt.read_text(encoding="utf-8")), value)
        self.assertEqual((self.output / "marker").read_text(), "canonical evidence")
        self.assertEqual((self.root / ".build/marker").read_text(), "canonical build")
        return receipt.parent, value

    def test_ten_real_driver_attempts_preserve_canonical_reports(self):
        def archived_before_next(root, attempt, env):
            number = int(attempt.name.rsplit("-", 1)[1])
            if number > 1:
                previous = attempt.parent / f"attempt-{number - 1:02d}/result.json"
                self.assertEqual(json.loads(previous.read_text())["status"], "passed")
            return run_driver(root, attempt, env)

        archive, result = self.series(archived_before_next)
        self.assertEqual(result["status"], "passed", result)
        self.assertEqual(len(result["attempts"]), 10)
        self.assertEqual(len({item["census_sha256"] for item in result["attempts"]}), 1)
        self.assertEqual(len(list(archive.glob("attempt-*/report/chunk-*.xml"))), 10)
        self.assertEqual(len(list(archive.glob("attempt-*/report/chunk-*.watchdog"))), 20)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
        for attempt in result["attempts"]:
            self.assertEqual((attempt["xctest"], attempt["swift-testing"]), (1, 1))
            self.assertEqual(attempt["driver_exit"], 0)
            self.assertIn("list.txt", attempt["evidence_sha256"])

    def test_hosted_series_matches_the_normal_swift_testing_admission_policy(self):
        labels = {"GITHUB_ACTIONS": "true", "RUNNER_OS": "macOS", "RUNNER_ARCH": "ARM64",
                  "RUNNER_ENVIRONMENT": "github-hosted"}
        forbidden = {"GITHUB_TOKEN": "synthetic-only", "GITHUB_SHA": self.sha,
                     "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "999"}
        for profile in (labels, {**labels, "RUNNER_ENVIRONMENT": "self-hosted"}):
            with (self.subTest(profile=profile), patch.dict(os.environ, {**profile, **forbidden}),
                  patch("verify_parallel_series.ATTEMPTS", 1)):
                archive, result = self.series()
                self.assertEqual(result["status"], "passed", result)
                hosted = profile == labels
                self.assertEqual(result["runner_profile"],
                                 "github-hosted-macos-arm64" if hosted else "native-default")
                driver_log = (archive / "attempt-01/driver.log").read_text()
                self.assertEqual("не более 2 активных тест-кейсов" in driver_log, hosted)

    def test_separate_native_feed_is_archived_and_cannot_certify_tampered_receipts(self):
        (self.root / ".build/native-feed").touch()
        with patch("verify_parallel_series.ATTEMPTS", 1):
            archive, result = self.series()
        self.assertEqual(result["status"], "passed", result)
        attempt, = result["attempts"]
        self.assertEqual((attempt["xctest"], attempt["swift-testing"], attempt["shards"]), (1, 2, 3))
        report = archive / "attempt-01/report"
        marker, = report.glob("chunk-*.isolated")
        self.assertEqual(attempt["evidence_sha256"][marker.name], sha256(marker.read_bytes()).hexdigest())
        xml, watchdog, timing = (marker.with_suffix(suffix) for suffix in (".xml", ".watchdog", ".time"))
        ordinary = [path for path in sorted(report.glob("chunk-*.time")) if path != timing]
        self.assertEqual(len(ordinary), 2)
        worker, start, end = map(int, timing.read_text().split())
        self.assertTrue(all(int(path.read_text().split()[0]) != worker for path in ordinary))
        self.assertGreaterEqual(start, max(int(path.read_text().split()[2]) for path in ordinary))
        self.assertTrue(all("--no-parallel" not in path.with_suffix(".watchdog").read_text()
                            for path in ordinary))
        self.assertIn("--no-parallel --xunit-output", watchdog.read_text())
        recheck_archive(archive, result["attempts"])

        old_marker, old_watchdog, old_xml, old_timing = (
            path.read_bytes() for path in (marker, watchdog, xml, timing)
        )
        skipped_xml = old_xml.replace(b'tests="1" skipped="0"', b'tests="0" skipped="1"').replace(
            b' time="0.001"/>', b'><skipped/></testcase>')
        skipped_watchdog = old_watchdog.replace(sha256(old_xml).hexdigest().encode(),
                                               sha256(skipped_xml).hexdigest().encode())
        stray = ordinary[0].with_suffix(".isolated")
        stale_worker = int(ordinary[0].read_text().split()[0])
        stale_watchdog = old_watchdog.replace(f"/{worker}/build".encode(), f"/{stale_worker}/build".encode())
        controls = (
            ("missing marker", "isolated native feed shard", {marker: None}),
            ("invalid marker", "isolated native feed shard", {marker: b"not native"}),
            ("stray marker", "unexpected isolated shard marker", {stray: old_marker}),
            ("orphan marker", "unexpected isolated shard marker", {report / "chunk-9999.isolated": old_marker}),
            ("lost flag", "watchdog receipt", {watchdog: old_watchdog.replace(b" --no-parallel", b"")}),
            ("skipped with valid digest", "native feed test was skipped", {xml: skipped_xml,
                                                                           watchdog: skipped_watchdog}),
            ("overlap", "did not follow ordinary workers", {timing: f"{worker} 0 {end}\n".encode()}),
            ("same worker", "did not follow ordinary workers", {timing: f"{stale_worker} {start} {end}\n".encode(),
                                                                  watchdog: stale_watchdog}),
        )
        for label, error, files in controls:
            with self.subTest(label=label):
                original = {path: path.read_bytes() if path.exists() else None for path in files}
                try:
                    for path, changed in files.items():
                        if changed is None:
                            path.unlink()
                        else:
                            path.write_bytes(changed)
                    with self.assertRaisesRegex(Incomplete, error):
                        inspect_report(report)
                    with self.assertRaisesRegex(Incomplete, "attempt evidence changed"):
                        recheck_archive(archive, result["attempts"])
                finally:
                    for path, before in original.items():
                        if before is None:
                            path.unlink()
                        else:
                            path.write_bytes(before)
        self.assertEqual(timing.read_bytes(), old_timing)
        # The same parsed marker with different bytes still cannot replace
        # its previously archived receipt.
        marker.write_bytes(old_marker.rstrip(b"\n"))
        self.assertNotEqual(inspect_report(report)["evidence_sha256"][marker.name],
                            attempt["evidence_sha256"][marker.name])
        with self.assertRaisesRegex(Incomplete, "attempt evidence changed"):
            recheck_archive(archive, result["attempts"])
        marker.write_bytes(old_marker)
        recheck_archive(archive, result["attempts"])

    def test_replay_refuses_existing_attempt_instead_of_overwriting(self):
        def replay(root, attempt, env):
            code = run_driver(root, attempt, env)
            self.assertEqual(code, 0)
            report = attempt / "report"
            marker = report / "keep"
            marker.write_text("do not erase")
            process = subprocess.run(["bash", str(root / "scripts/test-parallel.sh")],
                                     cwd=root, env=env, capture_output=True, timeout=10)
            self.assertNotEqual(process.returncode, 0, process.stdout)
            self.assertEqual(marker.read_text(), "do not erase")
            return process.returncode

        _, result = self.series(replay)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual(len(result["attempts"]), 1)

    def test_driver_never_removes_xml_planted_during_discovery(self):
        scripts = self.root / "scripts"
        actual_watchdog = SCRIPTS / "test-watchdog.sh"
        # Exercise the actual driver and watchdog safely: no process-table
        # scanning, real Swift, or waiting on host-owned processes.
        self.command_file(scripts / "test-watchdog.sh", f"""#!/bin/bash
pgrep() {{ return 1; }}
sleep() {{ command sleep 0.02; }}
source {str(actual_watchdog)!r} "$@"
""")
        child_or_plant = r"""
if "--disable-xctest" in args:
    (Path(".build") / "swift-child-ran").touch()
    report = Path(args[args.index("--xunit-output") + 1])
    report.write_text(
        '<testsuites><testsuite name="TestResults" tests="1" skipped="0" failures="0" errors="0">'
        '<testcase classname="FixtureTests.Demo" name="asyncTest()" time="0.001"/>'
        '</testsuite></testsuites>'
    )
    print("◇ Test asyncTest() started.\n✔ Test asyncTest() passed after 0.001 seconds.")
    raise SystemExit(0)
if "--disable-swift-testing" in args:
    print("Test Case '-[FixtureTests.Demo testSync]' started.")
    print("Test Case '-[FixtureTests.Demo testSync]' passed (0.001 seconds).")
    raise SystemExit(0)
if args[:3] == ["test", "list", "--skip-build"]:
    attempt = Path("logs/test-parallel-series") / os.environ["MYCODER_NATIVE_SERIES_ATTEMPT"]
    (attempt / "report/chunk-0001.xml").write_bytes(b"pre-existing fixture receipt\n")
"""
        self.command_file(self.root / ".build/bin/swift",
                          SWIFT.replace("args = sys.argv[1:]", "args = sys.argv[1:]\n" + child_or_plant, 1))
        self.git("add", str(scripts / "test-watchdog.sh"))
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgSign=false", "commit", "-qm", "exercise actual owned watchdog")
        self.sha = self.git("rev-parse", "HEAD")

        archive, result = self.series()
        self.assertEqual(result["status"], "incomplete", result)
        self.assertEqual(len(result["attempts"]), 1)
        report = archive / "attempt-01/report"
        self.assertEqual((report / "chunk-0001.xml").read_bytes(), b"pre-existing fixture receipt\n")
        self.assertIn("owned series output already exists", (report / "chunk-0001.watchdog").read_text())
        self.assertFalse((self.root / ".build/swift-child-ran").exists())

    def test_dirty_or_wrong_checkout_has_terminal_failure_without_launch(self):
        def no_launch(*_args):
            self.fail("preflight must not start tests")

        _, result = self.series(no_launch, sha="a" * 40)
        self.assertEqual(result["attempts"], [])
        self.assertIn("wrong checkout or revision", result["reason"])
        (self.root / "Package.swift").write_text("// modified\n")
        _, result = self.series(no_launch)
        self.assertEqual(result["status"], "incomplete")
        self.assertIn("not clean", result["reason"])

    def test_ignored_swiftpm_inputs_are_not_part_of_the_attested_sha(self):
        exclude = self.root / ".git/info/exclude"
        with exclude.open("a", encoding="utf-8") as stream:
            stream.write("/Package@swift-6.3.swift\n/vendor/SQLite.swift/Package@swift-6.3.swift\n")
        generated = (".build/generated/Allowed.swift", "logs/test-parallel-series/Allowed.swift",
                     "docs/tmp/Example.swift")
        for name in generated:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("// not compiled SwiftPM input\n")
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
        check_checkout(self.root, self.sha, os.environ.copy())

        inputs = ("myCoder/CoreTests/tmp/Extra.swift", "myCoder/Sources/Core/tmp/Extra.swift",
                  "myCoder/Tests/tmp/CaseVariant.SWIFT", "Package@swift-6.3.swift",
                  "vendor/SQLite.swift/Package@swift-6.3.swift",
                  "vendor/SQLite.swift/Sources/SQLite/tmp/Extra.swift")
        for name in inputs:
            with self.subTest(name=name):
                path = self.root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("// ignored SwiftPM input, not part of HEAD\n")
                try:
                    self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
                    def no_launch(*_args):
                        self.fail("ignored SwiftPM input must not launch tests")

                    _, result = self.series(no_launch)
                    self.assertEqual(result["status"], "incomplete")
                    self.assertEqual(result["attempts"], [])
                    self.assertIn("ignored SwiftPM input", result["reason"])
                finally:
                    path.unlink()

    def test_index_flags_cannot_hide_changed_swiftpm_inputs(self):
        inputs = {"myCoder/CoreTests/Checked In.swift": ("--assume-unchanged",),
                  "Package.swift": ("--skip-worktree",),
                  "vendor/SQLite.swift/Package.swift": ("--skip-worktree", "--assume-unchanged"),
                  "vendor/SQLite.swift/Sources/SQLite/Checked.swift": ("--assume-unchanged",)}
        for name in (*inputs, "docs/Reference.swift"):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("// exact tracked content\n")
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgSign=false", "commit", "-qm", "tracked SwiftPM inputs")
        self.sha = self.git("rev-parse", "HEAD")
        self.git("update-index", "--assume-unchanged", "docs/Reference.swift")
        check_checkout(self.root, self.sha, os.environ.copy())

        for name, flags in inputs.items():
            with self.subTest(name=name, flags=flags):
                path = self.root / name
                original = path.read_bytes()
                for flag in flags:
                    self.git("update-index", flag, "--", name)
                path.write_text("// hidden modification, outside HEAD\n")
                try:
                    self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
                    index = self.git("ls-files", "-v", "--", name)
                    self.assertIn(index[0], "hSs")

                    def no_launch(*_args):
                        self.fail("Git-hidden SwiftPM input must not start tests")

                    _, result = self.series(no_launch)
                    self.assertEqual(result["status"], "incomplete")
                    self.assertEqual(result["attempts"], [])
                    self.assertIn("Git index flags", result["reason"])
                    self.assertEqual(self.git("ls-files", "-v", "--", name), index)
                finally:
                    path.write_bytes(original)
                    for flag in flags:
                        self.git("update-index", "--no-" + flag[2:], "--", name)
                check_checkout(self.root, self.sha, os.environ.copy())

    def test_preflight_between_attempts_has_terminal_result(self):
        real_git = shutil.which("git")
        git = self.root / ".build/bin/git"
        code = f"""#!/bin/sh
if [ -e .build/fail-next-preflight ]; then exit 32; fi
exec '{real_git}' "$@"
"""
        self.command_file(git, code)

        def transient_git_error(root, attempt, env):
            # Allow the first post-run git calls, then fail second preflight.
            return run_driver(root, attempt, env)

        calls = 0

        def host(_root, _env):
            nonlocal calls
            calls += 1
            if calls == 2:
                (self.root / ".build/fail-next-preflight").touch()
            return {"host_probe": "synthetic"}

        _, result = self.series(transient_git_error, host=host)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual([item["status"] for item in result["attempts"]], ["passed"])
        self.assertIn("32", result["reason"])

    def test_watchdog_timeout_is_archived_and_never_retried(self):
        (self.root / ".build/timeout").touch()
        archive, result = self.series()
        self.assertEqual(result["status"], "incomplete")
        attempt, = result["attempts"]
        self.assertEqual(attempt["watchdog_timeouts"], 2)
        self.assertIn("124", (archive / "attempt-01/report/chunk-0001.exit").read_text())
        self.assertIn("TIMEOUT", (archive / "attempt-01/report/chunk-0001.watchdog").read_text())

    def test_discovery_must_not_change_between_full_runs(self):
        def changed(root, attempt, env):
            if attempt.name == "attempt-02":
                (root / ".build/changed-census").touch()
            return run_driver(root, attempt, env)

        _, result = self.series(changed)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual([item["status"] for item in result["attempts"]], ["passed", "incomplete"])
        self.assertIn("discovery or skipped cases changed", result["reason"])

    def test_missing_or_corrupt_raw_evidence_fails_even_after_driver_success(self):
        def invalidate(root, attempt, env):
            code = run_driver(root, attempt, env)
            self.assertEqual(code, 0)
            report = attempt / "report"
            mutations = {
                "discovery": ("list.txt", lambda path: path.unlink()),
                "xunit": ("chunk-0001.xml", lambda path: path.unlink()),
                "xunit-mismatch": ("chunk-0001.xml", lambda path: path.write_text(
                    path.read_text().replace("asyncTest", "otherTest"))),
                "watchdog": ("chunk-0001.watchdog", lambda path: path.unlink()),
                "xctest-log": ("chunk-0002.log", lambda path: path.write_text("truncated")),
                "unfinished": ("chunk-0002.watchdog", lambda path: path.write_text("watchdog: start pid=1\n")),
                "orphans-enabled": ("chunk-0001.watchdog", lambda path: path.write_text(
                    path.read_text().replace("watchdog: orphan sweep disabled (isolated process group)\n", ""))),
                "bad-timing": ("chunk-0001.time", lambda path: path.write_text("1 2 1\n")),
                "missing-build": ("build.log", lambda path: path.unlink()),
                "claim-filter": ("claimed/0001", lambda path: path.write_text(
                    "swift-testing\n^DefinitelyNotThePlannedSuite/\n")),
                "swapped-watchdog": ("chunk-0001.watchdog", lambda path: path.write_bytes(
                    (report / "chunk-0002.watchdog").read_bytes())),
                "foreign-swift-log": ("chunk-0001.log", lambda path: path.write_text("unrelated log\n")),
            }
            file, mutate = mutations[case]
            mutate(report / file)
            return code

        for case in ("discovery", "xunit", "xunit-mismatch", "watchdog", "xctest-log", "unfinished",
                     "orphans-enabled", "bad-timing", "missing-build", "claim-filter",
                     "swapped-watchdog", "foreign-swift-log"):
            with self.subTest(case=case):
                _, result = self.series(invalidate)
                self.assertEqual(result["status"], "incomplete", result)
                self.assertEqual(len(result["attempts"]), 1)

    def test_valid_xunit_from_an_earlier_attempt_cannot_replace_current_receipt(self):
        watchdog = self.root / "scripts/test-watchdog.sh"
        source = watchdog.read_text()
        marker = '    log.write_text("↷ Test asyncTest() skipped.'
        insert = source.index(marker)
        watchdog.write_text(source[:insert] + """
    number = os.environ["MYCODER_NATIVE_SERIES_ATTEMPT"][-2:]
    report.write_text(report.read_text().replace('time="0.001"', 'time="0.' + number + '"'))
""" + source[insert:])
        self.git("add", str(watchdog))
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgSign=false", "commit", "-qm", "distinct xUnit per fixture attempt")
        self.sha = self.git("rev-parse", "HEAD")

        def replace_with_prior_xml(root, attempt, env):
            code = run_driver(root, attempt, env)
            self.assertEqual(code, 0)
            if attempt.name == "attempt-02":
                current, = (attempt / "report").glob("chunk-*.xml")
                prior, = (attempt.parent / "attempt-01/report").glob("chunk-*.xml")
                self.assertIn(b'time="0.02"', current.read_bytes())
                self.assertIn(b'time="0.01"', prior.read_bytes())
                current.write_bytes(prior.read_bytes())
            return code

        _, result = self.series(replace_with_prior_xml)
        self.assertEqual(result["status"], "incomplete", result)
        self.assertEqual([item["status"] for item in result["attempts"]], ["passed", "incomplete"])
        self.assertIn("watchdog", result["reason"])

    def test_interrupt_records_current_attempt_and_keeps_earlier_evidence(self):
        def interrupt(root, attempt, env):
            if attempt.name == "attempt-02":
                raise KeyboardInterrupt
            return run_driver(root, attempt, env)

        archive, result = self.series(interrupt)
        self.assertEqual(result["reason"], "interrupted")
        self.assertEqual([item["status"] for item in result["attempts"]], ["passed", "incomplete"])
        self.assertEqual(inspect_report(archive / "attempt-01/report")["shards"], 2)
        self.assertTrue((archive / "attempt-02/result.json").is_file())

    def test_interrupt_inside_receipt_write_preserves_terminal_outcome(self):
        dump = json.dump
        calls = 0

        def interrupt_third_receipt(*args, **kwargs):
            nonlocal calls
            calls += 1
            if calls == 3:
                args[1].write('{"status": "torn')
                raise KeyboardInterrupt
            return dump(*args, **kwargs)

        def no_launch(*_args):
            self.fail("receipt was interrupted before launching")
        with patch("verify_parallel_series.json.dump", side_effect=interrupt_third_receipt):
            archive, result = self.series(no_launch)
        self.assertEqual(result["reason"], "interrupted")
        attempt, = result["attempts"]
        self.assertEqual(attempt["status"], "incomplete")
        self.assertEqual(json.loads((archive / "attempt-01/result.json").read_text()), attempt)
        self.assertEqual(list(archive.rglob(".result.json.*")), [])

    def test_all_explicit_skips_do_not_certify_execution(self):
        (self.root / ".build/skip-all").touch()
        _, result = self.series()
        self.assertEqual(result["status"], "incomplete")
        self.assertIn("not just skip", result["reason"])
        attempt, = result["attempts"]
        self.assertEqual(attempt["driver_exit"], 0)

    def test_final_receipt_refuses_tampered_prior_attempt(self):
        def tamper(root, attempt, env):
            if attempt.name == "attempt-10":
                earlier = attempt.parent / "attempt-01/report/chunk-0001.log"
                earlier.write_text(earlier.read_text() + "extra content after certification\n")
            return run_driver(root, attempt, env)

        _, result = self.series(tamper)
        self.assertEqual(len(result["attempts"]), 10)
        self.assertEqual(result["status"], "incomplete")
        self.assertIn("attempt evidence changed", result["reason"])

    def test_actual_owned_watchdog_leaves_foreign_pid_and_times_out_own_child(self):
        # Source the real watchdog but emulate only the process table and clock.
        # The synthetic foreign PID is never passed to the OS kill builtin.
        wrapper = r"""
pgrep() {
    if [ "$1" = -f ]; then
        printf 'enumerated\n' >>"$FIXTURE_ROOT/foreign"
        printf '9999999\n'
        return 0
    fi
    return 1
}
ps() {
    if [ "$2" = ppid= ]; then echo 1; else echo 0; fi
}
kill() {
    if [ "${!#}" = 9999999 ]; then
        printf '%s\n' "$*" >>"$FIXTURE_ROOT/foreign"
        return 0
    fi
    builtin kill "$@"
}
date() { if [ -e "$FIXTURE_ROOT/poll" ]; then echo 121; else echo 120; fi; }
sleep() {
    [ "$1" = 5 ] || return 0
    for ((i=0; i<300; i++)); do
        [ -s "$FIXTURE_ROOT/pid" ] && break
        command sleep 0.01
    done
    [ -s "$FIXTURE_ROOT/pid" ] || exit 70
    touch "$FIXTURE_ROOT/poll"
}
source "$@"
"""
        child = """
import os, time
from pathlib import Path
(Path(os.environ["FIXTURE_ROOT"]) / "pid").write_text(str(os.getpid()))
time.sleep(5)
"""
        for scoped in ("1", "0"):
            with self.subTest(sweep_orphans=scoped):
                root = self.root / f".build/watchdog-{scoped}"
                root.mkdir()
                env = {**os.environ, "WATCHDOG_SWEEP_ORPHANS": scoped, "FIXTURE_ROOT": str(root),
                       "WATCHDOG_TIMEOUT": "1", "WATCHDOG_STALL": "60",
                       "WATCHDOG_LOG": str(root / "child.log")}
                result = subprocess.run(
                    ["bash", "-c", wrapper, "fixture", str(SCRIPTS / "test-watchdog.sh"),
                     sys.executable, "-c", child],
                    cwd=root, env=env, capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, 124, result.stdout + result.stderr)
                self.assertIn("watchdog: TIMEOUT 1s reached", result.stderr)
                if scoped == "1":
                    self.assertEqual((root / "foreign").read_text(), "enumerated\n-TERM 9999999\n")
                else:
                    self.assertFalse((root / "foreign").exists(), result.stdout)
                    self.assertIn("orphan sweep disabled", result.stdout)
                with self.assertRaises(ProcessLookupError):
                    os.kill(int((root / "pid").read_text()), 0)

    def test_scoped_watchdog_hashes_its_completed_child_log(self):
        log = self.root / ".build/complete.log"
        wrapper = 'pgrep() { exit 90; }; sleep() { command sleep 0.02; }; source "$@"'
        env = {**os.environ, "WATCHDOG_SWEEP_ORPHANS": "0", "WATCHDOG_LOG": str(log)}
        result = subprocess.run(
            ["bash", "-c", wrapper, "fixture", str(SCRIPTS / "test-watchdog.sh"), "printf", "fixture"],
            cwd=self.root, env=env, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(log.read_bytes(), b"fixture")
        self.assertIn(f"watchdog: child-log-sha256 {sha256(b'fixture').hexdigest()}", result.stdout)

    def test_actual_scoped_watchdog_binds_its_swift_xunit_and_refuses_redirect(self):
        wrapper = 'pgrep() { exit 90; }; sleep() { command sleep 0.02; }; source "$@"'
        report = self.root / "logs/test-parallel-series" / ("a" * 32) / "attempt-01/report"
        report.mkdir(parents=True)
        for case, success in (("present", True), ("missing", False), ("linked", False), ("foreign", False)):
            with self.subTest(case=case):
                log = (self.root / ".build/foreign.log" if case == "foreign"
                       else report / f"chunk-{1 + ('present', 'missing', 'linked').index(case):04d}.log")
                expected = log.with_suffix(".xml")
                fixture = b"<testsuites/>"
                if case in {"present", "foreign"}:
                    command = [sys.executable, "-c",
                               "from pathlib import Path; import sys; Path(sys.argv[1]).write_bytes(b'<testsuites/>'); print('fixture')",
                               str(expected)]
                else:
                    command = ["printf", "fixture"]
                if case == "linked":
                    unrelated = self.root / ".build/unrelated.xml"
                    unrelated.write_bytes(fixture)
                    expected.symlink_to(unrelated)
                env = {**os.environ, "WATCHDOG_SWEEP_ORPHANS": "0", "WATCHDOG_SERIES_SWIFT_XUNIT": "1",
                       "WATCHDOG_LOG": str(log)}
                result = subprocess.run(
                    ["bash", "-c", wrapper, "fixture", str(SCRIPTS / "test-watchdog.sh"), *command],
                    cwd=self.root, env=env, capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(result.returncode, 0 if success else 1, result.stdout + result.stderr)
                if success:
                    self.assertIn("watchdog: child-xunit-sha256 " + sha256(fixture).hexdigest(), result.stdout)
                    self.assertIn("watchdog: command exited code=0", result.stdout)
                else:
                    self.assertNotIn("watchdog: child-xunit-sha256", result.stdout)
                    self.assertNotIn("watchdog: command exited code=0", result.stdout)
                    if case in {"linked", "foreign"}:
                        self.assertFalse(log.exists(), "rejected child must not start")
                    if case == "foreign":
                        self.assertFalse(expected.exists())

    def test_outer_timeout_only_signals_its_own_driver_process_group(self):
        (self.root / "scripts/test-parallel.sh").write_text(
            '#!/bin/bash\nprintf "%s" "$$" >.build/owned-driver-pid\nexec sleep 20\n'
        )
        attempt = self.root / ".build/outer-timeout"
        attempt.mkdir()
        other = subprocess.Popen(["sleep", "20"], start_new_session=True)
        try:
            with patch("verify_parallel_series.ATTEMPT_SECONDS", 0.5):
                with self.assertRaises(subprocess.TimeoutExpired):
                    run_driver(self.root, attempt, os.environ)
            self.assertIsNone(other.poll())
            owned = int((self.root / ".build/owned-driver-pid").read_text())
            with self.assertRaises(ProcessLookupError):
                os.kill(owned, 0)
        finally:
            other.terminate()
            other.wait(timeout=5)

    def test_archive_refuses_symlinked_logs_without_writing_outside_checkout(self):
        outside = self.root / ".build/outside"
        outside.mkdir()
        (self.root / "logs").rename(self.root / ".build/original-logs")
        (self.root / "logs").symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(Incomplete, "unsafe archive directory"):
            execute_series(self.root, self.sha)
        self.assertEqual(list(outside.iterdir()), [])

    @unittest.skipUnless(sys.platform != "darwin", "native host would try the real driver")
    def test_cli_never_certifies_linux_as_native(self):
        target = self.root / "scripts/verify_parallel_series.py"
        shutil.copy2(SCRIPTS / target.name, target)
        self.git("add", target)
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgSign=false", "commit", "-qm", "fixture verifier")
        result = subprocess.run([sys.executable, str(target), "--sha", self.git("rev-parse", "HEAD")],
                                cwd=self.root, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("macOS-only", result.stderr)
        self.assertFalse(list((self.root / "logs/test-parallel-series").glob("*/attempt-*")))


if __name__ == "__main__":
    unittest.main()
