#!/usr/bin/env python3
"""Exercise the real test-parallel report without launching workers."""
from pathlib import Path
import subprocess
import sys
import os
import re
import tempfile
import unittest
from xml.etree import ElementTree


DRIVER = Path(__file__).with_name("test-parallel.sh").read_text(encoding="utf-8")
PLANNER = DRIVER.split("<<'PY' || exit 1\n", 1)[1].split("\nPY\n", 1)[0]
WORKER = "run_chunk() {" + DRIVER.split("run_chunk() {", 1)[1].split("\npids=", 1)[0]
SCHEDULER = "pids=" + DRIVER.split("\npids=", 1)[1].split("\ndefaults_cleanup_failed=", 1)[0]

WIDTH_POLICY = 'swift_testing_width=""' + DRIVER.split(
    'swift_testing_width=""', 1
)[1].split('\nstart=$(date', 1)[0]
SUMMARY = DRIVER.split(
    "python3 - \"$OUT\" \"$SHARDS\" \"$wall\" <<'PY'\n", 1
)[1].split("\nPY\n", 1)[0]

FIRST = "FixtureTests.First/one()"
SECOND = "FixtureTests.Second/two(_:)"
XC_FIRST = "FixtureTests.First/testA"
XC_SECOND = "FixtureTests.Second/testB"
NATIVE_FEED = "myCoderTests.ChatFeedBodyIsolationTests/providerConnectivityDoesNotRebuildFeed()"


def xctest_case(event, status="passed", start="started."):
    return (
        f"Test Case '{event}' {start}\n"
        f"Test Case '{event}' {status} (0.010 seconds).\n"
    )


def xunit(entries, *, failures="0", errors="0"):
    root = ElementTree.Element("testsuites")
    skipped = sum(outcome == "skipped" for _, outcome in entries)
    suite = ElementTree.SubElement(root, "testsuite", name="TestResults",
                                  tests=str(len(entries) - skipped), skipped=str(skipped),
                                  failures=failures, errors=errors)
    for test_id, outcome in entries:
        owner, name = test_id.rsplit("/", 1)
        case = ElementTree.SubElement(suite, "testcase", classname=owner, name=name)
        if outcome in {"passed", "failure", "error"}:
            case.set("time", "0.001")
        if outcome is not None and outcome != "passed":
            ElementTree.SubElement(case, outcome)
    return ElementTree.tostring(root, encoding="unicode")


class ParallelTestSummaryTests(unittest.TestCase):
    def summarize(self, log, code=0, count=None, *, planned=(FIRST, SECOND),
                  report=None, kind="swift-testing", first_log=None, broken_log=False, watchdog=None):
        with tempfile.TemporaryDirectory(prefix="mycoder-parallel-summary-") as directory:
            root = Path(directory)
            (root / "queue").mkdir()
            (root / "claimed").mkdir()
            (root / "claimed/0001").write_text(kind + "\nfixture\n", encoding="utf-8")
            (root / "chunk-0001.count").write_text(str(len(planned) if count is None else count),
                                                   encoding="utf-8")
            (root / "chunk-0001.ids").write_text("\n".join(planned), encoding="utf-8")
            if isinstance(code, bytes):
                (root / "chunk-0001.exit").write_bytes(code)
            elif code is not None:
                (root / "chunk-0001.exit").write_text(str(code), encoding="utf-8")
            (root / "chunk-0001.time").write_text("1 1000 1001", encoding="utf-8")
            if broken_log:
                (root / "chunk-0001.log").symlink_to(root / "missing-log")
            elif log is not None:
                (root / "chunk-0001.log").write_text(log, encoding="utf-8")
            if report is not None:
                (root / "chunk-0001.xml").write_text(report, encoding="utf-8")
            if first_log is not None:
                (root / "chunk-0001.first.log").write_text(first_log, encoding="utf-8")
            if watchdog is not None:
                (root / "chunk-0001.watchdog").write_text(watchdog, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-B", "-c", SUMMARY, directory, "1", "1"],
                capture_output=True, text=True, timeout=10,
            )
            self.assertEqual((root / "summary.txt").read_text(encoding="utf-8"), result.stdout)
            return result

    def test_claimed_missing_log_stays_failed_even_with_complete_xml(self):
        xml = xunit([(FIRST, "passed"), (SECOND, "passed")])
        for code, broken, expected in (
            (0, False, "код 0"),
            (None, False, "нет кода завершения"),
            ("malformed", False, "нет кода завершения"),
            (b"\xff", False, "нет кода завершения"),
            (0, True, "код 0"),
        ):
            with self.subTest(code=code, broken=broken):
                result = self.summarize(None, code=code, report=xml, broken_log=broken)
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"порция 0001: отсутствует журнал тестов, {expected}", result.stdout)
                self.assertIn("Неполный прогон", result.stdout)
                self.assertNotIn("Упавших и зависших нет.", result.stdout)

    def test_zero_exit_does_not_hide_an_unfinished_swift_test(self):
        result = self.summarize(
            "◇ Test first() started.\n◇ Test second() started.\n",
            report=xunit([(FIRST, "passed"), (SECOND, None)]),
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("тест не завершён в отчёте xUnit: " + SECOND, result.stdout)

    def test_missing_or_truncated_xml_never_passes_even_with_clean_log(self):
        log = "◇ Test run started.\n✔ Test run with 2 tests in 1 suite passed after 0.004 seconds.\n"
        for report in (None, "", "<testsuites><testsuite>", "<testsuites/>"):
            with self.subTest(report=report):
                result = self.summarize(log, report=report)
                self.assertEqual(result.returncode, 1)
                self.assertIn("не подтверждён полный прогон", result.stdout)
                self.assertNotIn("не закончился: run\n", result.stdout)

    def test_each_distinct_identity_must_complete_once(self):
        duplicate_titles = '◇ Test "same" started.\n◇ Test "same" started.\n'
        success = self.summarize(duplicate_titles, report=xunit([(FIRST, "passed"), (SECOND, "passed")]))
        self.assertEqual(success.returncode, 0)
        for entries in ([(FIRST, "passed")], [(FIRST, "passed"), (FIRST, "passed")],
                        [(FIRST, "passed"), ("OtherTests.Wrong/two(_:)", "passed")]):
            with self.subTest(entries=entries):
                blocked = self.summarize(duplicate_titles, report=xunit(entries))
                self.assertEqual(blocked.returncode, 1)
                self.assertIn("идентификаторы xUnit не совпадают с планом", blocked.stdout)

    def test_argument_case_events_and_interleaved_text_do_not_gate_green_xml(self):
        result = self.summarize(
            "◇ Test run started.\n"
            '◇ Test "parameterized" started.\n'
            '◇ Test case passing 1 argument x → 1 to "parameterized" started.\n'
            '✔ Test "parameterized" with 2 test cases p<some other stdout>assed after 0.004 seconds.\n'
            '↷ Test "marked skipped: a fixture" skipped: "disabled in this fixture".\n',
            report=xunit([(FIRST, "skipped"), (SECOND, "passed")]),
        )
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Упавших и зависших нет.", result.stdout)

    def test_only_explicit_skips_may_omit_time(self):
        result = self.summarize('↷ Test "disabled" skipped.\n', planned=(FIRST,),
                                report=xunit([(FIRST, "skipped")]))
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_reported_failures_or_errors_cannot_be_green_on_zero_exit(self):
        cases = [(FIRST, "passed"), (SECOND, "passed")]
        for report in (xunit(cases, failures="1"), xunit(cases, errors="1"),
                       xunit([(FIRST, "passed"), (SECOND, "failure")])):
            with self.subTest(report=report):
                self.assertEqual(self.summarize("", report=report).returncode, 1)

    def test_multiple_argument_issues_count_as_one_failed_test(self):
        report = xunit([(FIRST, "passed"), (SECOND, "failure")], failures="2")
        report = report.replace("<failure />", "<failure /><failure />")
        result = self.summarize(
            '✘ Test "parameterized" failed after 0.001 seconds.\n'
            '✘ Test case passing 1 argument n → 0 to "parameterized" recorded an issue at source:1.\n',
            code=1, report=report,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("завершено 2 из 2, упало 1", result.stdout)
        self.assertNotIn("упал: case passing", result.stdout)

    def test_disagreed_aggregate_count_and_nonfinite_times_fail(self):
        good = xunit([(FIRST, "passed"), (SECOND, "passed")])
        for report in (good.replace('tests="2"', 'tests="1"'), good.replace('time="0.001"', 'time="NaN"')):
            with self.subTest(report=report):
                self.assertEqual(self.summarize("", report=report).returncode, 1)

    def test_wrong_planned_count_and_duplicate_plans_fail(self):
        good = xunit([(FIRST, "passed"), (SECOND, "passed")])
        for planned, count in (((), 2), ((FIRST, FIRST), 2), ((FIRST, SECOND), 3)):
            with self.subTest(planned=planned, count=count):
                result = self.summarize("", count=count, planned=planned, report=good)
                self.assertEqual(result.returncode, 1)
                self.assertIn("повреждён план идентификаторов", result.stdout)

    def test_nonzero_exit_and_watchdog_win_even_over_a_complete_report(self):
        good = xunit([(FIRST, "passed"), (SECOND, "passed")])
        for code, expected in ((1, "код 1"), (124, "ЗАВИСЛА (снята watchdog)"), (137, "код 137")):
            with self.subTest(code=code):
                result = self.summarize("", code=code, report=good)
                self.assertEqual(result.returncode, 1)
                self.assertIn(expected, result.stdout)

    def test_swift_helper_signal_reported_even_after_test_starts_without_exposing_arguments(self):
        result = self.summarize(
            "◇ Test first() started.\n"
            "✔ Test interleaved error: Process '/tool/swiftpm-testing-helper --fixture DO_NOT_PRINT' "
            "exited with unexpected signal code 5\n",
            code=1, report="<testsuites>",
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("тестовый процесс завершился по сигналу 5", result.stdout)
        self.assertIn("нет полного отчёта xUnit", result.stdout)
        self.assertNotIn("DO_NOT_PRINT", result.stdout)

    def test_watchdog_keeps_stall_and_total_timeout_distinct(self):
        for message, reason in (
            ("STALL no output growth for 180s", "нет роста журнала 180 с"),
            ("TIMEOUT 1800s reached", "истёк общий лимит 1800 с"),
        ):
            with self.subTest(message=message):
                result = self.summarize(
                    "◇ Test first() started.\n", code=124,
                    watchdog="watchdog: start cmd: DO_NOT_PRINT\n"
                             f"watchdog: {message} — killing tree of 999\n",
                )
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"watchdog: {reason}", result.stdout)
                self.assertNotIn("DO_NOT_PRINT", result.stdout)
                self.assertNotIn("999", result.stdout)
        no_receipt = self.summarize(
            "◇ Test first() started.\n", code=124,
            watchdog="test output: watchdog: STALL no output growth for 180s — killing tree of 999\n",
        )
        self.assertEqual(no_receipt.returncode, 1)
        self.assertNotIn("нет роста журнала", no_receipt.stdout)
        self.assertIn("ЗАВИСЛА (снята watchdog)", no_receipt.stdout)

    def test_global_nested_and_unicode_xml_ids_match_swift_discovery(self):
        planned = ("FixtureTests.globalTest()", "FixtureTests.Parent/Nested/факт()")
        report = xunit([("FixtureTests/globalTest()", "passed"),
                         ("FixtureTests.Parent.Nested/факт()", "passed")])
        self.assertEqual(self.summarize("", planned=planned, report=report).returncode, 0)
        wrong = xunit([("FixtureTests/globalTest()", "passed"),
                        ("FixtureTests.Parent/Nested", "passed")])
        self.assertEqual(self.summarize("", planned=planned, report=wrong).returncode, 1)

    def test_nested_failure_inside_skip_cannot_count_as_explicit_skip(self):
        report = xunit([(FIRST, "skipped")]).replace("<skipped />", "<skipped><failure /></skipped>")
        self.assertEqual(self.summarize("", planned=(FIRST,), report=report).returncode, 1)

    def test_shared_suite_in_both_frameworks_has_two_independent_chunks(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-parallel-plan-") as directory:
            root = Path(directory)
            listing = root / "list.txt"
            listing.write_text("FixtureTests.Mixed/swiftTest()\nFixtureTests.Mixed/testXCTest\n", encoding="utf-8")
            subprocess.run([sys.executable, "-B", "-c", PLANNER, str(listing), "2", "", directory],
                           check=True, capture_output=True, text=True, timeout=10)
            self.assertEqual((root / "queue/0001").read_text().splitlines()[0], "swift-testing")
            self.assertEqual((root / "queue/0002").read_text().splitlines()[0], "xctest")
            self.assertEqual((root / "chunk-0001.ids").read_text().splitlines(),
                             ["FixtureTests.Mixed/swiftTest()"])
            self.assertEqual((root / "chunk-0002.ids").read_text().splitlines(),
                             ["FixtureTests.Mixed/testXCTest"])
            self.assertEqual((root / "chunk-0002.count").read_text(), "1")

    def test_native_feed_planner_reserves_only_the_exact_suite_and_preserves_inventory(self):
        foreign = NATIVE_FEED.replace("myCoderTests", "OthermyCoderTests", 1)
        lookalike = NATIVE_FEED.replace("ChatFeedBodyIsolationTests/", "ChatFeedBodyIsolationTestsExtra/")
        second_native = NATIVE_FEED.replace("providerConnectivityDoesNotRebuildFeed()", "futureCheck()")
        inventory = (FIRST, NATIVE_FEED, SECOND, second_native, foreign, lookalike, XC_FIRST)
        with tempfile.TemporaryDirectory(prefix="mycoder-feed-partition-") as directory:
            root = Path(directory)
            listing = root / "list.txt"
            records = [item + "/Chat Feed.swift:23:6" if item == NATIVE_FEED else item for item in inventory]
            listing.write_text("\n".join(records) + "\n", encoding="utf-8")
            subprocess.run([sys.executable, "-B", "-c", PLANNER, str(listing), "1", "", directory],
                           check=True, capture_output=True, text=True, timeout=10)
            marker, = root.glob("chunk-*.isolated")
            native = marker.stem.removeprefix("chunk-")
            self.assertEqual(marker.read_text(), "native UI\n")
            self.assertEqual((root / f"chunk-{native}.ids").read_text().splitlines(),
                             [NATIVE_FEED, second_native])
            self.assertEqual((root / f"chunk-{native}.count").read_text(), "2")
            planned = [item for path in root.glob("chunk-*.ids") for item in path.read_text().splitlines()]
            self.assertCountEqual(planned, inventory)
            kind, native_filter = (root / "queue" / native).read_text().splitlines()
            self.assertEqual(kind, "swift-testing")
            self.assertEqual([value for value in inventory if re.search(native_filter, value)],
                             [NATIVE_FEED, second_native])

    def test_native_feed_has_later_standalone_receipt_and_cannot_be_skipped(self):
        for outcome in ("passed", "skipped"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory(
                    prefix="mycoder-feed-standalone-") as directory:
                root = Path(directory)
                (root / "queue").mkdir()
                (root / "claimed").mkdir()
                (root / "chunk-0002.isolated").write_text("native UI\n", encoding="utf-8")
                for index, identity, status in (("0001", FIRST, "passed"), ("0002", NATIVE_FEED, outcome)):
                    selector = "^" + re.escape(identity.split("/", 1)[0] + "/")
                    (root / "queue" / index).write_text(f"swift-testing\n{selector}\n", encoding="utf-8")
                    (root / f"chunk-{index}.count").write_text("1", encoding="utf-8")
                    (root / f"chunk-{index}.ids").write_text(identity + "\n", encoding="utf-8")
                    (root / f"chunk-{index}.fixture.xml").write_text(xunit([(identity, status)]), encoding="utf-8")
                command = root / "test-watchdog.sh"
                command.write_text(
                    '#!/bin/bash\nset -eu\n'
                    'serial=0\n'
                    'for arg in "$@"; do\n'
                    '  xml="$arg"\n'
                    '  if [ "$arg" = --no-parallel ]; then serial=$((serial + 1)); fi\n'
                    'done\n'
                    'if [ -f "${xml%.xml}.isolated" ]; then\n'
                    '  test "$serial" -eq 1\n'
                    '  test -f "$OUT/ordinary-finished"\n'
                    '  test -f "$OUT/chunk-0001.time"\n'
                    '  test -f "$OUT/chunk-0001.exit"\n'
                    '  printf "isolated\n" >>"$OUT/stage-order"\n'
                    'else\n'
                    '  test "$serial" -eq 0\n'
                    '  printf "parallel\n" >>"$OUT/stage-order"\n'
                    '  : >"$OUT/ordinary-finished"\n'
                    'fi\n'
                    'printf "%s %s\n" "$WATCHDOG_STALL" "$WATCHDOG_TIMEOUT" >>"$OUT/timeouts"\n'
                    'printf "fixture receipt\n" >"$WATCHDOG_LOG"\n'
                    'cp "${xml%.xml}.fixture.xml" "$xml"\n',
                    encoding="utf-8")
                command.chmod(0o755)
                env = {**os.environ, "OUT": directory, "TMPROOT": directory, "SCRIPT_DIR": directory,
                       "MODE": "ignore-lock", "STALL": "180", "TIMEOUT": "1800"}
                subprocess.run(
                    ["bash", "-uc", WORKER + "\nworkers=1\n" + SCHEDULER],
                    check=True, env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual((root / "stage-order").read_text().splitlines(), ["parallel", "isolated"])
                self.assertEqual((root / "timeouts").read_text().splitlines(), ["180 1800", "180 1800"])
                self.assertEqual(list((root / "queue").iterdir()), [])
                self.assertEqual((root / "chunk-0001.time").read_text().split()[0], "1")
                self.assertEqual((root / "chunk-0002.time").read_text().split()[0], "2")
                self.assertTrue((root / "claimed/0002").is_file())
                for index in ("0001", "0002"):
                    self.assertEqual((root / f"chunk-{index}.exit").read_text().strip(), "0")
                result = subprocess.run([sys.executable, "-B", "-c", SUMMARY, directory, "1", "1"],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0 if outcome == "passed" else 1, result.stdout)
                if outcome == "skipped":
                    self.assertIn("нативная проверка ленты пропущена", result.stdout)
                else:
                    native = root / "chunk-0002.isolated"
                    for bad_name in ("chunk-0001.isolated", "chunk-9999.isolated", native.name):
                        with self.subTest(marker=bad_name):
                            bad_marker = root / bad_name
                            if bad_marker == native:
                                native.unlink()
                            else:
                                bad_marker.write_bytes(native.read_bytes())
                            result = subprocess.run(
                                [sys.executable, "-B", "-c", SUMMARY, directory, "1", "1"],
                                capture_output=True, text=True, timeout=10)
                            self.assertEqual(result.returncode, 1, result.stdout)
                            self.assertIn("нативная проверка ленты не запланирована отдельно", result.stdout)
                            if bad_marker != native:
                                bad_marker.unlink()

    def test_planner_preserves_unicode_suite_and_global_test_ids(self):
        discovered = (
            "FixtureTests.MixedXCTest/testAlpha",
            "FixtureTests.Ordinary/alpha()",
            "FixtureTests.Кириллица/проверка()",
            "FixtureTests.глобальный()",
            "FixtureTests.🧮()",
        )
        with tempfile.TemporaryDirectory(prefix="mycoder-parallel-discovery-") as directory:
            root = Path(directory)
            listing = root / "list.txt"
            listing.write_text("\n".join(discovered) + "\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-B", "-c", PLANNER, str(listing), "2", "FixtureTests", directory],
                check=True, capture_output=True, text=True, timeout=10,
            )
            observed = [line for ids in root.glob("chunk-*.ids")
                        for line in ids.read_text(encoding="utf-8").splitlines()]
            self.assertCountEqual(observed, discovered)
            self.assertIn("5 тестов", result.stdout)

    def test_planner_normalizes_source_locations_but_filters_exact_module(self):
        listed = (
            "FixtureTests.Mixed/Inside/swiftTest()/Acceptance.swift:5:10",
            "FixtureTests.globalMatch()/Мой файл.swift:8:2",
            "FixtureTests.Legacy/testOne",
            "OtherFixtureTests.Mixed/Inside/swiftTest()/Acceptance.swift:5:10",
            "OtherFixtureTests.globalMatch()/Мой файл.swift:8:2",
            "OtherFixtureTests.Legacy/testOne",
        )
        with tempfile.TemporaryDirectory(prefix="mycoder-parallel-source-location-") as directory:
            root = Path(directory)
            listing = root / "list.txt"
            listing.write_text("\n".join(listed) + "\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "-B", "-c", PLANNER, str(listing), "1", "FixtureTests", directory],
                capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            ids = [item for report in root.glob("chunk-*.ids")
                   for item in report.read_text(encoding="utf-8").splitlines()]
            self.assertCountEqual(ids, (
                "FixtureTests.Mixed/Inside/swiftTest()", "FixtureTests.globalMatch()",
                "FixtureTests.Legacy/testOne",
            ))
            filters = [path.read_text(encoding="utf-8").splitlines()[1]
                       for path in (root / "queue").iterdir()]
            for selected, foreign in zip(listed[:3], listed[3:]):
                with self.subTest(selected=selected):
                    self.assertEqual(sum(bool(re.search(pattern, selected)) for pattern in filters), 1)
                    self.assertFalse(any(re.search(pattern, foreign) for pattern in filters))

    def test_planner_rejects_malformed_and_ambiguous_source_locations(self):
        for entries in (
            (FIRST + "/Acceptance.swift:missing:10",),
            (FIRST + "/Acceptance.swift:0:10",),
            (FIRST + "/Acceptance.swift:4:10", FIRST + "/Other.swift:9:8"),
        ):
            with self.subTest(entries=entries), tempfile.TemporaryDirectory(
                prefix="mycoder-parallel-bad-source-location-"
            ) as directory:
                root = Path(directory)
                listing = root / "list.txt"
                listing.write_text("\n".join(entries) + "\n", encoding="utf-8")
                result = subprocess.run(
                    [sys.executable, "-B", "-c", PLANNER, str(listing), "1", "", directory],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("строка ", result.stderr)
                self.assertFalse(list(root.glob("chunk-*.ids")))

    def test_planner_does_not_silently_drop_invalid_discovery_rows(self):
        for invalid in ("warning not a discovered test", "FixtureTests.Suite/()", "FixtureTests.MissingMethod",
                        "OtherTests.Suite//duplicate()"):
            with self.subTest(invalid=invalid), tempfile.TemporaryDirectory(
                prefix="mycoder-parallel-invalid-discovery-"
            ) as directory:
                root = Path(directory)
                listing = root / "list.txt"
                listing.write_text(FIRST + "\n" + invalid + "\n", encoding="utf-8")
                result = subprocess.run(
                    [sys.executable, "-B", "-c", PLANNER, str(listing), "2", "FixtureTests", directory],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("строка 2", result.stderr)
                self.assertFalse(list(root.glob("chunk-*.ids")))

    def test_width_policy_only_applies_on_verified_hosted_macos(self):
        profiles = (
            ("true", "macOS", "ARM64", "github-hosted", "6.3.3", "2"),
            ("true", "macOS", "ARM64", "github-hosted", "6.3.4", ""),
            ("true", "macOS", "ARM64", "self-hosted", "6.3.3", ""),
            ("true", "macOS", "X64", "github-hosted", "6.3.3", ""),
            ("true", "Linux", "ARM64", "github-hosted", "6.3.3", ""),
            ("", "macOS", "ARM64", "github-hosted", "6.3.3", ""),
        )
        for actions, runner, arch, hosted, version, expected in profiles:
            with self.subTest(actions=actions, runner=runner, arch=arch,
                              hosted=hosted, version=version):
                env = {**os.environ, "GITHUB_ACTIONS": actions, "RUNNER_OS": runner,
                       "RUNNER_ARCH": arch, "RUNNER_ENVIRONMENT": hosted, "TEST_SWIFT_VERSION": version}
                result = subprocess.run(
                    ["bash", "-uc", 'swift() { printf "Apple Swift version %s (fixture)\\n" '
                     '"$TEST_SWIFT_VERSION"; }\n' + WIDTH_POLICY +
                     '\nprintf "width=%s\\n" "$swift_testing_width"'],
                    check=True, env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.stdout.splitlines()[-1], "width=" + expected)

    def test_verified_width_reaches_the_swift_worker_without_changing_reports(self):
        for kind, expected in (("swift-testing", "2"), ("xctest", "")):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory(
                    prefix="mycoder-worker-policy-") as directory:
                root = Path(directory)
                (root / "claimed").mkdir()
                (root / "claimed/0001").write_text(kind + "\nfixture\n", encoding="utf-8")
                command = root / "test-watchdog.sh"
                command.write_text(
                    '#!/bin/bash\nprintf "%s\\n" "$@" >"$OUT/args"\n'
                    'printf "%s %s\\n" "$WATCHDOG_STALL" "$WATCHDOG_TIMEOUT" >"$OUT/timeouts"\n'
                    'printf "%s\\n" "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-}" >"$OUT/width"\n'
                    'printf "first attempt\\n" >"$WATCHDOG_LOG"\nexit 124\n',
                    encoding="utf-8",
                )
                command.chmod(0o755)
                env = {**os.environ, "OUT": directory, "TMPROOT": directory, "SCRIPT_DIR": directory,
                       "STALL": "180", "TIMEOUT": "1800"}
                env.pop("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH", None)
                only = "--disable-xctest" if kind == "swift-testing" else "--disable-swift-testing"
                subprocess.run(
                    ["bash", "-uc", WORKER + f'\nswift_testing_width=2; extra=--ignore-lock; '
                     f'only={only}; run_attempt 0001 {kind} "$TMPROOT/chunk"'],
                    env=env, check=True, capture_output=True, text=True, timeout=10)
                args = ["swift", "test", "--skip-build", "--ignore-lock", only, "--disable-sandbox",
                        "--filter", "fixture"]
                if kind == "swift-testing":
                    args += ["--xunit-output", str(root / "chunk-0001.xml")]
                self.assertEqual((root / "args").read_text().splitlines(), args)
                self.assertEqual((root / "timeouts").read_text().strip(), "180 1800")
                self.assertEqual((root / "chunk-0001.exit").read_text().strip(), "124")
                self.assertEqual((root / "chunk-0001.log").read_text(), "first attempt\n")
                self.assertEqual((root / "width").read_text().strip(), expected)

    def test_swift_failure_or_abnormal_exit_is_never_replaced_by_retry(self):
        for code in ("1", "124", "137"):
            with self.subTest(code=code), tempfile.TemporaryDirectory(prefix="mycoder-parallel-worker-") as directory:
                root = Path(directory)
                (root / "queue").mkdir()
                (root / "claimed").mkdir()
                (root / "queue/0001").write_text("swift-testing\nfixture\n", encoding="utf-8")
                command = root / "test-watchdog.sh"
                command.write_text(
                    '#!/bin/bash\nprintf ".\\n" >>"$OUT/calls"\n'
                    'printf "torn text\\n" >"$WATCHDOG_LOG"\nexit "$FIXTURE_CODE"\n',
                    encoding="utf-8",
                )
                command.chmod(0o755)
                env = {**os.environ, "OUT": directory, "TMPROOT": directory, "SCRIPT_DIR": directory,
                       "MODE": "ignore-lock", "STALL": "180", "TIMEOUT": "1800", "FIXTURE_CODE": code}
                subprocess.run(["bash", "-uc", "sleep() { :; }\n" + WORKER + "\nworker 1"],
                               env=env, check=True, capture_output=True, text=True, timeout=10)
                self.assertEqual((root / "calls").read_text(), ".\n")
                self.assertEqual((root / "chunk-0001.exit").read_text().strip(), code)
                self.assertFalse((root / "chunk-0001.first.log").exists())

    def test_xctest_completion_and_timeout_diagnostics_still_use_console(self):
        planned = (XC_FIRST, XC_SECOND)
        complete = xctest_case("-[FixtureTests.First testA]")
        self.assertEqual(self.summarize(complete, planned=(XC_FIRST,), kind="xctest").returncode, 0)
        unfinished = complete + "Test Case '-[FixtureTests.Second testB]' started.\n"
        ordinary = self.summarize(unfinished, planned=planned, kind="xctest")
        self.assertEqual(ordinary.returncode, 1)
        self.assertIn("не закончился: -[FixtureTests.Second testB]", ordinary.stdout)
        watchdog = self.summarize(unfinished, code=124, planned=planned, kind="xctest")
        self.assertEqual(watchdog.returncode, 1)
        self.assertIn("ЗАВИСЛА (снята watchdog)", watchdog.stdout)
        self.assertIn("не закончился: -[FixtureTests.Second testB]", watchdog.stdout)

    def test_xctest_qualified_nested_skips_and_expected_failure_keep_native_terminal_status(self):
        start = "Test Case '-[FixtureTests.Outer.First testA]' started.\n"
        expected_issue = "Expected failure in fixture (allowed by XCTest)\n"
        end = "Test Case '-[FixtureTests.Outer.First testA]' passed (0.010 seconds).\n"
        log = start + expected_issue + end + xctest_case("-[FixtureTests.Second testB]", "skipped")
        result = self.summarize(log, planned=("FixtureTests.Outer/First/testA", XC_SECOND),
                                kind="xctest")
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_xctest_an_incomplete_foreign_duplicate_or_failed_case_cannot_be_green(self):
        event_a, event_b = "-[FixtureTests.First testA]", "-[FixtureTests.Second testB]"
        case_a, case_b = xctest_case(event_a), xctest_case(event_b)
        planned = (XC_FIRST, XC_SECOND)
        for log in ("", case_a, case_a + case_a, case_a + xctest_case("-[ForeignTests.Second testB]"),
                    case_a + xctest_case(event_b, "failed"),
                    case_a + case_b.splitlines(keepends=True)[-1]):
            with self.subTest(log=log):
                self.assertEqual(self.summarize(log, planned=planned, kind="xctest").returncode, 1)
        for bad_plan in ((), (XC_FIRST, XC_FIRST), (XC_FIRST, "Second/testB")):
            with self.subTest(plan=bad_plan):
                self.assertEqual(self.summarize(case_a + case_b, planned=bad_plan,
                                                kind="xctest").returncode, 1)

    def test_xctest_requires_a_preceding_start_for_each_terminal_without_serializing_all_cases(self):
        case_a = xctest_case("-[FixtureTests.First testA]").splitlines(keepends=True)
        case_b = xctest_case("-[FixtureTests.Second testB]").splitlines(keepends=True)
        ordered = "".join((case_a[0], case_b[0], case_b[1], case_a[1]))
        reordered = "".join((case_a[1], case_b[0], case_b[1], case_a[0]))
        self.assertEqual(sorted(ordered.splitlines()), sorted(reordered.splitlines()))
        self.assertEqual(self.summarize(ordered, planned=(XC_FIRST, XC_SECOND),
                                        kind="xctest").returncode, 0)
        blocked = self.summarize(reordered, planned=(XC_FIRST, XC_SECOND), kind="xctest")
        self.assertEqual(blocked.returncode, 1)
        self.assertIn("завершение XCTest без одного предшествующего старта", blocked.stdout)

    def test_xctest_unique_linux_alias_is_proof_but_ambiguity_never_is(self):
        start = "started at 2026-12-20 21:04:00.101"
        short = xctest_case("First.testA", start=start)
        self.assertEqual(self.summarize(short, planned=(XC_FIRST,), kind="xctest").returncode, 0)
        ambiguous = self.summarize(short + short, planned=(XC_FIRST, "ForeignTests.First/testA"),
                                   kind="xctest")
        self.assertEqual(ambiguous.returncode, 1)
        self.assertIn("неоднозначный идентификатор", ambiguous.stdout)

    def test_xctest_legacy_retry_cannot_replace_an_unknown_first_attempt(self):
        case_a, case_b = (xctest_case("-[FixtureTests.First testA]"),
                          xctest_case("-[FixtureTests.Second testB]"))
        for log in (case_a, case_a + case_b):
            for first_log in ("", "error: executable unavailable",
                              "Test Case '-[FixtureTests.First testA]' failed (0.010 seconds)."):
                result = self.summarize(log, planned=(XC_FIRST, XC_SECOND), kind="xctest",
                                        first_log=first_log)
                self.assertEqual(result.returncode, 1)
                self.assertIn("исход первой попытки не подтверждён", result.stdout)

    def test_xctest_worker_preserves_original_failure_log_status_and_watchdog(self):
        mac_failure = "Test Case '-[FixtureTests.First testA]' failed (0.010 seconds)."
        linux_start = "Test Case 'First.testA' started at 2026-12-20 21:04:00.101"
        linux_failure = "Test Case 'First.testA' failed (0.010 seconds)"
        suite_crash = ("Test Suite 'Selected tests' started at 2026-12-20 21:04:00.101\n"
                       "error: Exited with unexpected signal code 11")
        normalized_signal = "error: Exited with unexpected signal code 11"
        prelaunch = "error: exec error: posix_spawn error: No such file or directory (2)"
        cases = (("1", mac_failure), ("1", linux_start), ("1", linux_failure),
                 ("1", suite_crash), ("1", normalized_signal), ("1", prelaunch),
                 ("1", ""), ("124", ""), ("128", ""), ("137", ""), ("139", ""),
                 ("143", ""), ("255", ""))
        for code, first_text in cases:
            with self.subTest(code=code, first_text=first_text), tempfile.TemporaryDirectory(
                prefix="mycoder-parallel-worker-"
            ) as directory:
                root = Path(directory)
                (root / "queue").mkdir()
                (root / "claimed").mkdir()
                (root / "queue/0001").write_text("xctest\nfixture\n", encoding="utf-8")
                planned = root / "chunk-0001.ids"
                planned.write_text(XC_FIRST + "\n", encoding="utf-8")
                command = root / "test-watchdog.sh"
                command.write_text(
                    '#!/bin/bash\n'
                    'if [ -f "$OUT/calls" ]; then printf ".\n" >>"$OUT/calls"; exit 0; fi\n'
                    'printf ".\n" >>"$OUT/calls"\n'
                    'printf "%s\n" "$FIRST_TEXT" >"$WATCHDOG_LOG"\n'
                    'printf "first watchdog result %s\n" "$FIXTURE_CODE"\n'
                    'exit "$FIXTURE_CODE"\n',
                    encoding="utf-8",
                )
                command.chmod(0o755)
                env = {**os.environ, "OUT": directory, "TMPROOT": directory, "SCRIPT_DIR": directory,
                       "MODE": "ignore-lock", "STALL": "180", "TIMEOUT": "1800",
                       "FIRST_TEXT": first_text, "FIXTURE_CODE": code}
                subprocess.run(["bash", "-uc", "sleep() { :; }\n" + WORKER + "\nworker 1"],
                               env=env, check=True, capture_output=True, text=True, timeout=10)
                self.assertEqual((root / "calls").read_text(), ".\n")
                self.assertFalse((root / "chunk-0001.first.log").exists())
                self.assertEqual((root / "chunk-0001.exit").read_text().strip(), code)
                self.assertEqual((root / "chunk-0001.log").read_text(), first_text + "\n")
                self.assertEqual((root / "chunk-0001.watchdog").read_text(),
                                 "first watchdog result " + code + "\n")
                self.assertEqual(planned.read_text(), XC_FIRST + "\n")


if __name__ == "__main__":
    unittest.main()
