#!/usr/bin/env python3
"""Integration regressions for diff-coverage: generate input with actual Git."""

import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
import unittest
from unittest.mock import patch

from diff_coverage import changed_lines, llvm_view_line_counts, native_line_verifier, parse_lcov


PARSER = Path(__file__).with_name("diff_coverage.py").resolve()
PROFILE_HELPER = Path(__file__).with_name("diff_coverage_profile.py").resolve()
OLD_SWIFT = '''func measured(_ flag: Bool) -> Int {
    let label = """
original
"""
    if flag { return 10 }
    return 20
}
'''
NEW_SWIFT = OLD_SWIFT.replace("original", "++ b/not-a-file.swift").replace(
    "return 10", "return 11").replace("return 20", "return 22")


class LLVMViewLineTests(unittest.TestCase):
    def test_llvm_view_preserves_unicode_separators_within_physical_lines(self):
        first = "func a() {}; func b() {} // left\u2028right"
        second = "func missing() {}"
        third = "a()"
        native_rows = [f"    1|      1|{first}",
                       f"    2|      0|{second}", f"    3|      1|{third}"]
        for newline in ("\n", "\r\n"):
            for trailing in ("", newline):
                with self.subTest(newline=newline, trailing=trailing):
                    source = newline.join((first, second, third)) + trailing
                    view = newline.join(native_rows) + newline * 2
                    self.assertEqual(llvm_view_line_counts(view, source), {1: 1, 2: 0, 3: 1})
                    self.assertIsNone(llvm_view_line_counts(view.replace("right", "wrong"), source))
                    self.assertIsNone(llvm_view_line_counts(view.replace("    2|", "    3|"), source))


class DiffDestinationTests(unittest.TestCase):
    def test_unmapped_hunks_fail_closed_at_cli(self):
        patch = ("diff --git a/Measure.swift b/Measure.swift\n"
                 "--- a/Measure.swift\n+++ b/Measure.swift\n"
                 "@@ -1 +1 @@\n-old\n+new\n")
        cases = (
            ("no-prefix", patch.replace("a/Measure.swift", "Measure.swift")
                               .replace("b/Measure.swift", "Measure.swift"),
             "Git diff destination needs the b/ prefix"),
            ("missing destination", patch.replace("+++ b/Measure.swift\n", ""),
             "Git diff hunk has no destination header"),
            ("empty destination", patch.replace("+++ b/Measure.swift", "+++ b/"),
             "Git diff destination needs the b/ prefix"),
            ("added line to deleted destination", patch.replace("+++ b/Measure.swift", "+++ /dev/null"),
             "Deleted Git diff destination has new lines"),
        )
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            diff = root / "change.diff"
            lcov = root / "coverage.lcov"
            lcov.write_text(f"SF:{root / 'Measure.swift'}\nDA:1,0\nLF:1\nLH:0\nend_of_record\n",
                            encoding="utf-8")
            args = [sys.executable, str(PARSER), "--lcov", str(lcov), "--diff", str(diff),
                    "--root", str(root), "--threshold", "95"]
            for name, malformed, message in cases:
                with self.subTest(name=name):
                    diff.write_text(malformed, encoding="utf-8")
                    result = subprocess.run(args, capture_output=True, text=True, check=False)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn(message, result.stderr)
                    self.assertEqual(result.stdout, "")

            diff.write_text(patch, encoding="utf-8")
            result = subprocess.run(args, capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("0.0% изменённых строк (порог 95%)", result.stdout)
            deletion = patch.replace("+++ b/Measure.swift", "+++ /dev/null")
            deletion = deletion.replace("@@ -1 +1 @@\n-old\n+new\n", "@@ -1 +0,0 @@\n-old\n")
            diff.write_text(deletion, encoding="utf-8")
            result = subprocess.run(args, capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("100.0% изменённых строк (порог 95%)", result.stdout)


    def test_added_line_count_rejects_ambiguous_patch_before_coverage(self):
        good = ("diff --git a/Measure.swift b/Measure.swift\n"
                "--- a/Measure.swift\n+++ b/Measure.swift\n"
                "@@ -1 +1 @@\n-old\n+new\n")
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "change.diff"
            args = [sys.executable, str(PARSER), "--diff", str(path), "--count-added-lines"]
            for patch, count in ((good, "1"), ("", "0")):
                with self.subTest(count=count):
                    path.write_text(patch)
                    result = subprocess.run(args, capture_output=True, text=True, check=False)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), count)
            for patch in (good.replace("+new\n", ""), "not a Git patch\n",
                          "diff --git a/Measure.swift b/Measure.swift\n"
                          "Binary files a/Measure.swift and b/Measure.swift differ\n"):
                with self.subTest(patch=patch):
                    path.write_text(patch)
                    result = subprocess.run(args, capture_output=True, text=True, check=False)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertEqual(result.stdout, "")

    def test_supported_destinations_and_patch_without_hunks(self):
        quoted_rename = (r'diff --git "a/Old\011name.swift" "b/New\011name.swift"' + "\n"
                         + r'--- "a/Old\011name.swift"' + "\n"
                         + r'+++ "b/New\011name.swift"' + "\n"
                         + "@@ -4 +4 @@\n-old\n+new\n")
        spaced = ("diff --git a/A B.swift b/A B.swift\n"
                  "--- a/A B.swift\t\n+++ b/A B.swift\t\n"
                  "@@ -1 +1 @@\n-old\n+new\n")
        binary = ("diff --git a/asset.bin b/asset.bin\n"
                  "Binary files a/asset.bin and b/asset.bin differ\n")
        rename_only = ("diff --git a/Old.swift b/New.swift\nsimilarity index 100%\n"
                       "rename from Old.swift\nrename to New.swift\n")
        for patch, expected in (
            (quoted_rename, {"New\tname.swift": {4}}),
            (spaced, {"A B.swift": {1}}),
            (binary, {}),
            (rename_only, {}),
            ("", {}),
        ):
            with self.subTest(patch=patch):
                self.assertEqual(changed_lines(patch), expected)



class DiffCoverageGitTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.git("config", "commit.gpgsign", "false")
        # Include the pinned dependency in the fixture's first revision,
        # just like the real package. Only added local source is untracked.
        vendor = Path(__file__).resolve().parents[1] / "vendor" / "SQLite.swift"
        shutil.copytree(vendor, self.root / "vendor" / "SQLite.swift")

    def git(self, *args):
        return subprocess.check_output(
            ["git", *args], cwd=self.root, text=True,
            env={**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull},
        )

    def write(self, path, content):
        dest = self.root / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(content, encoding="utf-8")
        return dest

    def commit(self):
        self.git("add", ".")
        self.git("commit", "-qm", "base")

    def diff(self, quote=True):
        return self.git("-c", f"core.quotePath={str(quote).lower()}",
                        "diff", "--cached", "--unified=0", "--find-renames")

    def report(self, diff, records):
        diff_path = self.write("diff.txt", diff)
        lcov_path = self.root / "coverage.lcov"
        if records is None:
            lcov_path.unlink(missing_ok=True)
        else:
            lcov_path.write_text(records, encoding="utf-8")
        return subprocess.run(
            [sys.executable, str(PARSER), "--diff", str(diff_path),
             "--lcov", str(lcov_path), "--root", str(self.root), "--threshold", "95"],
            capture_output=True, text=True, check=False,
            env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"},
        )

    def test_hunk_payload_does_not_override_the_current_path(self):
        source = self.write("Measure.swift", OLD_SWIFT)
        self.commit()
        self.write("Measure.swift", NEW_SWIFT)
        self.git("add", ".")
        diff = self.diff()
        self.assertIn("\n+++ b/not-a-file.swift\n", diff)
        report = self.report(diff, f"SF:{source}\nDA:5,1\nDA:6,0\nend_of_record\n")
        self.assertEqual(report.returncode, 1, report.stdout + report.stderr)
        self.assertIn("50.0%", report.stdout)
        self.assertIn("без покрытия: 6", report.stdout)
        self.assertEqual(changed_lines(diff), {"Measure.swift": {3, 5, 6}})
        positive = self.report(diff, f"SF:{source}\nDA:5,1\nDA:6,1\nend_of_record\n")
        self.assertEqual(positive.returncode, 0, positive.stdout + positive.stderr)
        self.assertIn("100.0%", positive.stdout)

    def test_renamed_unicode_path_is_exact_with_or_without_core_quote_path(self):
        old = "Sources/old.swift"
        new = "Sources/Привет мир.swift"
        before = "let a = 0\nlet b = 0\nlet c = 0\nlet d = 0\nlet e = 0\n"
        self.write(old, before)
        self.commit()
        self.git("mv", old, new)
        self.write(new, before.replace("let e = 0", "let e = 1"))
        self.git("add", ".")
        for quote in True, False:
            with self.subTest(quote=quote):
                diff = self.diff(quote=quote)
                self.assertIn("rename from Sources/old.swift", diff)
                self.assertEqual(changed_lines(diff), {new: {5}})

    def test_lcov_preserves_unicode_separators_inside_swift_paths(self):
        path = "Sources/A\u2028B.swift"
        neighbor = "Sources/A\u2028C.swift"
        source = self.write(path, "let value = 0\n")
        other = self.write(neighbor, "let value = 0\n")
        self.commit()
        self.write(path, "let value = 1\n")
        self.git("add", ".")
        for quote in (True, False):
            diff = self.diff(quote=quote)
            self.assertEqual(changed_lines(diff), {path: {1}})
            for eol in ("\n", "\r\n"):
                for hit in (0, 1):
                    with self.subTest(quote=quote, eol=eol, hit=hit):
                        records = (
                            f"SF:{source}\nDA:1,{hit}\nLF:1\nLH:{hit}\nend_of_record\n"
                            f"SF:{other}\nDA:1,{1 - hit}\nLF:1\nLH:{1 - hit}\nend_of_record\n"
                        ).replace("\n", eol)
                        result = self.report(diff, records)
                        self.assertEqual(result.returncode, 0 if hit else 1,
                                         result.stdout + result.stderr)
                        self.assertIn(f"  {path}: {hit}/1", result.stdout)
                        self.assertNotIn(neighbor, result.stdout)

    def test_c_quoted_path_decodes_escaped_tab_and_quote(self):
        path = 'Sources/note\t"one".swift'
        self.write(path, "let a = 0\n")
        self.commit()
        self.write(path, "let a = 1\n")
        self.git("add", ".")
        diff = self.diff(quote=False)
        self.assertIn(r'\t\"one\"', diff)
        self.assertEqual(changed_lines(diff), {path: {1}})

    def test_deleted_and_rename_only_files_do_not_inflate_line_counts(self):
        self.write("Gone.swift", "let gone = 1\n")
        self.write("Move.swift", "let move = 1\n")
        self.write("NoNL.swift", "let old = 1")
        self.commit()
        self.git("rm", "Gone.swift")
        self.git("mv", "Move.swift", "Moved.swift")
        self.write("NoNL.swift", "let now = 2")
        self.write("New.swift", "let new = 4\n")
        self.git("add", ".")
        self.assertEqual(changed_lines(self.diff()), {"NoNL.swift": {1}, "New.swift": {1}})


    def test_missing_empty_truncated_and_inconsistent_lcov_are_not_coverage_percentages(self):
        source = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.commit()
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.git("add", ".")
        diff = self.diff()
        first = f"SF:{source}\n"
        for lcov in (None, "", first, first + "end_of_record\n",
                     first + "LH:0\nend_of_record\n",
                     first + "DA:1,1\n", first + "DA:1,1\nLF:2\nend_of_record\n",
                     first + "DA:1,1\nLH:0\nend_of_record\n",
                     first + "DA:1,1\nDA:1,0\nend_of_record\n",
                     first + "DA:1,-1\nend_of_record\n",
                     first + "DA:1,1\nend_of_record\nend_of_record\n",
                     first + f"SF:{self.root / 'Other.swift'}\nDA:1,1\nend_of_record\n"):
            with self.subTest(lcov=lcov):
                report = self.report(diff, lcov)
                self.assertEqual(report.returncode, 2, report.stdout + report.stderr)
                self.assertIn("отчёт LCOV", report.stderr)
                self.assertEqual(report.stdout, "")
        good = self.report(diff, first + "DA:1,1\nLF:1\nLH:1\nend_of_record\n")
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self.assertIn("100.0%", good.stdout)
        low = self.report(diff, first + "DA:1,0\nLF:1\nLH:0\nend_of_record\n")
        self.assertEqual(low.returncode, 1, low.stdout + low.stderr)
        self.assertIn("0.0%", low.stdout)
        self.assertNotIn("отчёт LCOV", low.stderr)

    def test_duplicate_file_records_or_source_aliases_are_not_a_coverage_result(self):
        source = self.write("Sources/Measure.swift", OLD_SWIFT)
        self.commit()
        self.write("Sources/Measure.swift", NEW_SWIFT)
        self.git("add", ".")
        diff = self.diff()

        def record(path, covered):
            return f"SF:{path}\nDA:5,1\nDA:6,{covered}\nLF:2\nLH:{1 + covered}\nend_of_record\n"

        low = record(source, 0)
        self.assertEqual(self.report(diff, low).returncode, 1)
        self.assertEqual(self.report(diff, record("Sources/Measure.swift", 1)).returncode, 0)
        for alias in (str(source), f"{self.root}/./Sources/Measure.swift", "Sources/Measure.swift",
                      "./Sources/Measure.swift"):
            for records in (low + record(alias, 1), record(alias, 1) + low):
                with self.subTest(alias=alias, records=records):
                    result = self.report(diff, records)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn("отчёт LCOV", result.stderr)
                    self.assertIn("запис", result.stderr)
                    self.assertEqual(result.stdout, "")

    def test_llvm_summary_overcount_is_ignored_only_for_unscored_records(self):
        source = self.write("Sources/Measure.swift", OLD_SWIFT)
        self.commit()
        self.write("Sources/Measure.swift", NEW_SWIFT)
        self.git("add", ".")
        diff = self.diff()
        # Swift LLVM 17 emits LF/LH from function summaries, DA from merged line data.
        generated = f"SF:{self.root / '.build/runner.swift'}\nDA:6,1\nDA:9,0\nLF:4\nLH:2\nend_of_record\n"
        unchanged = f"SF:{self.root / 'Tests/UnchangedTests.swift'}\nDA:2,1\nLF:3\nLH:2\nend_of_record\n"
        for negative_hits, expected_exit, percentage in ((0, 1, "50.0%"), (1, 0, "100.0%")):
            with self.subTest(negative_hits=negative_hits):
                measured = f"SF:{source}\nDA:5,1\nDA:6,{negative_hits}\nLF:2\nLH:{1 + negative_hits}\nend_of_record\n"
                result = self.report(diff, generated + unchanged + measured)
                self.assertEqual(result.returncode, expected_exit, result.stdout + result.stderr)
                self.assertIn(percentage, result.stdout)
                if expected_exit:
                    self.assertIn("без покрытия: 6", result.stdout)
        mismatched_measured = f"SF:{source}\nDA:5,1\nDA:6,1\nLF:3\nLH:2\nend_of_record\n"
        good_measured = mismatched_measured.replace("LF:3", "LF:2")
        for lcov in (
            generated + mismatched_measured,
            good_measured + generated.replace("end_of_record\n", ""),
            good_measured + generated.replace("DA:9,0", "DA:6,0"),
            good_measured + generated.replace("LH:2", "LH:4"),
            good_measured + generated.replace("LF:4", "LF:1"),
            good_measured + generated.replace("LH:2\n", ""),
            good_measured + generated.replace("DA:6,1\nDA:9,0\n", ""),
        ):
            with self.subTest(lcov=lcov):
                result = self.report(diff, lcov)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn("отчёт LCOV", result.stderr)
                self.assertEqual(result.stdout, "")

    def test_llvm_view_requires_exact_physical_lines(self):
        rendered = "    1|      1|one\n    2|       |two\n    3|  12.0k|three\n"
        self.assertEqual(llvm_view_line_counts(rendered, "one\ntwo\nthree\n"), {1: 1, 3: True})
        for bad in (rendered.replace("two", "wrong"),
                    rendered.replace("    2|", "    3|"),
                    rendered.replace("    2|       |two\n", ""),
                    rendered.replace("12.0k", "-1")):
            with self.subTest(view=bad):
                self.assertIsNone(llvm_view_line_counts(bad, "one\ntwo\nthree\n"))

    def test_measured_overcount_requires_complete_matching_native_lines(self):
        source = self.write("Tests/Changed.swift", "one\ntwo\nthree\n")
        binary = "/fixture binary"
        profile = "/fixture profile"
        records = f"SF:{source}\nDA:1,1\nDA:3,0\nLF:4\nLH:2\nend_of_record\n"
        view = b"    1|      1|one\n    2|       |two\n    3|      0|three\n"

        def show(args, *, stdout, **kwargs):
            self.assertEqual(args[:4], ["xcrun", "llvm-cov", "show", binary])
            self.assertEqual(args[4:6], ["-instr-profile", profile])
            self.assertEqual(args[-2:], ["--sources", str(source)])
            stdout.write(view)

        with patch("diff_coverage.subprocess.run", side_effect=show) as invoked:
            verifier = native_line_verifier(self.root, binary, profile)
            opts = {"is_measured_path": lambda _: True, "verify_measured_path": verifier}
            self.assertEqual(parse_lcov(records, **opts), {str(source): {1: 1, 3: 0}})
            for bad in (records.replace("DA:3,0\n", ""),
                        records.replace("DA:3,0", "DA:2,0"),
                        records.replace("DA:3,0", "DA:3,1"),
                        records.replace("DA:3,0", "DA:1,0")):
                with self.subTest(record=bad), self.assertRaises(ValueError):
                    parse_lcov(bad, **opts)
            self.assertEqual(invoked.call_count, 1)
            relative_records = records.replace(f"SF:{source}", "SF:Tests/Changed.swift")
            self.assertEqual(parse_lcov(relative_records, **opts), {"Tests/Changed.swift": {1: 1, 3: 0}})
        with patch("diff_coverage.subprocess.run", side_effect=subprocess.TimeoutExpired("llvm-cov", 15)):
            verifier = native_line_verifier(self.root, binary, profile)
            with self.assertRaises(ValueError):
                parse_lcov(records, is_measured_path=lambda _: True, verify_measured_path=verifier)

    def wrapper_fixture(self, lcov, *, seed_receipt=True):
        wrapper = self.write(
            "scripts/diff-coverage.sh", Path(__file__).with_name("diff-coverage.sh").read_text()
        )
        self.write("scripts/diff_coverage.py", PARSER.read_text())
        self.write("scripts/diff_coverage_profile.py", PROFILE_HELPER.read_text())
        self.write("scripts/finish_test_defaults.py", "# Cleaner has a separate behavioral fixture.\n")
        guard = Path(__file__).with_name("verify_vendor_sqlite.py").read_text()
        self.write("scripts/verify_vendor_sqlite.py", guard)
        profile_dir = ".build/debug/codecov"
        profile = self.write(f"{profile_dir}/default.profdata", "existing profile")
        binary = self.write(
            ".build/debug/myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests", "test input"
        )
        binary.chmod(0o755)
        if seed_receipt:
            proof = subprocess.check_output(
                [sys.executable, "-B", str(PROFILE_HELPER), "receipt", str(self.root),
                 self.git("rev-parse", "HEAD").strip(), str(profile), str(binary)],
                text=True,
            )
            self.write(f"{profile_dir}/.mycoder-diff-coverage-receipt.json", proof)
        probe = self.write(
            "fixtures/swift",
            '#!/bin/bash\n'
            'case "$*" in\n'
            '  "test --enable-code-coverage")\n'
            '    if [ "${FIXTURE_REFRESH:-1}" = "1" ]; then\n'
            '      printf "fresh fixture profile" >> "${FIXTURE_JSON%/*}/default.profdata" || exit 97\n'
            '    fi\n'
            '    exit "${FIXTURE_TEST_STATUS:-0}" ;;\n'
            '  "test --show-codecov-path") printf "%s\\n" "$FIXTURE_JSON"; exit "$FIXTURE_PROBE_STATUS" ;;\n'
            'esac\nexit 98\n',
        )
        exporter = self.write(
            "fixtures/xcrun",
            '#!/bin/bash\n'
            'if [[ "$*" == *"-summary-only"* ]]; then\n'
            '    cat "$FIXTURE_LLVM_SUMMARY" || exit 97\n'
            '    exit "${FIXTURE_LLVM_SUMMARY_STATUS:-0}"\n'
            'fi\n'
            'if [ -n "${FIXTURE_REPLACE_ARTIFACT:-}" ]; then\n'
            '    printf "other coverage artifact" > "$FIXTURE_REPLACE_ARTIFACT" || exit 96\n'
            'fi\ncat "$FIXTURE_LCOV"\n',
        )
        records = self.write("fixtures/coverage.lcov", lcov)
        for file in (probe, exporter):
            file.chmod(0o755)
        env = {
            **os.environ,
            "PATH": f"{probe.parent}:{os.environ['PATH']}",
            "SKIP_TESTS": "1",
            "THRESHOLD": "95",
            "FIXTURE_JSON": str(self.root / profile_dir / "myCoder.json"),
            "FIXTURE_LCOV": str(records),
            "FIXTURE_PROBE_STATUS": "0",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
        }
        env.pop("MYCODER_SCOPED_TEST_TARGET", None)
        return wrapper, env

    def provenance_fixture(self):
        source = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.commit()
        wrapper, env = self.wrapper_fixture(
            f"SF:{source}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n", seed_receipt=False,
        )

        def run(**overrides):
            return subprocess.run(
                ["bash", str(wrapper), base], check=False, capture_output=True, text=True,
                env={**env, **overrides},
            )

        profile_dir = Path(env["FIXTURE_JSON"]).parent
        receipt = profile_dir / ".mycoder-diff-coverage-receipt.json"
        binary = profile_dir.parent / "myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests"
        return run, receipt, profile_dir / "default.profdata", binary

    def assert_unreportable_profile(self, result, reason):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(reason, result.stderr)
        self.assertNotIn("изменённых строк (порог", result.stdout)

    def test_proven_empty_added_lines_do_not_invoke_swift_or_touch_coverage_artifacts(self):
        source = self.write("Measure.swift", "let keep = true\nlet remove = true\n")
        self.write("Package.swift", "// original manifest\n")
        self.commit()
        for change in ("deletion-only", "manifest-only", "mode-only"):
            with self.subTest(change=change):
                base = self.git("rev-parse", "HEAD").strip()
                if change == "deletion-only":
                    source.write_text("let keep = true\n")
                elif change == "manifest-only":
                    self.write("Package.swift", "// changed manifest\n")
                else:
                    source.chmod(0o755)
                self.commit()
                wrapper, env = self.wrapper_fixture("Must not read coverage.\n")
                codecov = Path(env["FIXTURE_JSON"]).parent
                receipt = codecov / ".mycoder-diff-coverage-receipt.json"
                profile = codecov / "default.profdata"
                before = receipt.read_bytes(), profile.read_bytes()
                result = subprocess.run(
                    ["bash", str(wrapper), base], capture_output=True, text=True, check=False,
                    env={**env, "SKIP_TESTS": "0", "FIXTURE_PROBE_STATUS": "71"},
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(result.stdout.strip(), "Diff coverage N/A: no eligible added Swift lines.")
                self.assertEqual((receipt.read_bytes(), profile.read_bytes()), before)
                self.assertFalse((codecov / "coverage.lcov").exists())

    def test_unresolved_coverage_base_is_not_an_empty_diff(self):
        self.write("Measure.swift", "let eligible = true\n")
        self.commit()
        wrapper, env = self.wrapper_fixture("Must not read coverage.\n")
        result = subprocess.run(
            ["bash", str(wrapper), "missing-fixture-base"], capture_output=True, text=True, check=False,
            env={**env, "SKIP_TESTS": "0", "FIXTURE_PROBE_STATUS": "71"},
        )
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("base", result.stderr)
        self.assertNotIn("N/A", result.stdout)
        self.assertNotIn("Не удалось определить путь к данным покрытия", result.stderr)

    def test_profile_reuse_requires_this_checkout_commit_and_both_artifact_bytes(self):
        run, receipt, profile, binary = self.provenance_fixture()
        self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")
        fresh = run(SKIP_TESTS="0")
        self.assertEqual(fresh.returncode, 0, fresh.stdout + fresh.stderr)
        self.assertIn("100.0% изменённых строк (порог 95%)", fresh.stdout)
        stored = json.loads(receipt.read_text())
        self.assertEqual(stored["commit"], self.git("rev-parse", "HEAD").strip())
        self.assertEqual(stored["checkout"], str(self.root.resolve()))
        self.assertEqual(run().returncode, 0)
        for file in (profile, binary):
            with self.subTest(file=file.name):
                before = file.read_bytes()
                file.write_bytes(b"different artifact")
                self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")
                file.write_bytes(before)
                self.assertEqual(run().returncode, 0)
        # No Swift edits: earlier code accepted these exact files despite HEAD changing.
        self.git("commit", "--allow-empty", "-qm", "new revision with identical Swift sources")
        self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")

    def test_scoped_graph_is_rejected_before_coverage_tests_or_reuse(self):
        run, receipt, profile, binary = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        artifacts = (receipt, profile, binary)
        before = [path.read_bytes() for path in artifacts]
        for scope in ("MyCoderLintTests", ""):
            for skip in ("0", "1"):
                with self.subTest(scope=scope, skip=skip):
                    result = run(MYCODER_SCOPED_TEST_TARGET=scope, SKIP_TESTS=skip,
                                 FIXTURE_PROBE_STATUS="97")
                    self.assert_unreportable_profile(result, "требует полного графа SwiftPM")
                    self.assertIn("MYCODER_SCOPED_TEST_TARGET", result.stderr)
                    self.assertNotIn("swift test", result.stdout)
                    self.assertNotIn("llvm-cov export", result.stdout)
                    self.assertEqual([path.read_bytes() for path in artifacts], before)
        self.assertEqual(run().returncode, 0)

    def test_old_receipt_without_graph_proof_requires_new_full_run(self):
        run, receipt, *_ = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        proof = json.loads(receipt.read_text())
        self.assertEqual(proof["swiftpm_graph"], "unscoped")
        self.assertEqual(proof["version"], 4)
        proof["version"] = 1
        del proof["swiftpm_graph"]
        receipt.write_text(json.dumps(proof, sort_keys=True) + "\n")
        self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        self.assertEqual(run().returncode, 0)

    def test_ignored_swift_test_or_alternate_manifest_cannot_attest_head(self):
        run, receipt, profile, binary = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        with (self.root / ".git/info/exclude").open("a", encoding="utf-8") as ignore:
            ignore.write("/myCoder/Tests/tmp/\n/Package.swift\n/Package@swift-6.3.swift\n/.build/\n"
                         "/vendor/SQLite.swift/Package@swift-6.3.swift\n"
                         "/vendor/SQLite.swift/Sources/SQLite/tmp/\n/vendor/SQLite.swift/.build/\n")
        artifacts = (receipt, profile, binary)
        before = [path.read_bytes() for path in artifacts]
        for name in ("myCoder/Tests/tmp/LocalCoverageTests.swift", "Package.swift",
                     "Package@swift-6.3.swift", "vendor/SQLite.swift/Package@swift-6.3.swift",
                     "vendor/SQLite.swift/Sources/SQLite/tmp/LocalExtra.swift"):
            hidden = self.write(name, "let ignoredLocalInput = true\n")
            self.assertEqual(self.git("check-ignore", name).strip(), name)
            try:
                for skip in ("0", "1"):
                    with self.subTest(name=name, skip=skip):
                        result = run(SKIP_TESTS=skip)
                        self.assert_unreportable_profile(result, "игнорируемые файлы Swift")
                        self.assertNotIn("swift test", result.stdout)
                        self.assertNotIn("llvm-cov export", result.stdout)
                        self.assertEqual([path.read_bytes() for path in artifacts], before)
            finally:
                hidden.unlink()
                if name.startswith("vendor/SQLite.swift/Sources/SQLite/"):
                    # The pin verifies directories too; remove our now-empty fixture directory.
                    hidden.parent.rmdir()

        # SwiftPM's own ignored generated sources outside target roots
        # are not local source inputs, and must not block a normal reuse.
        for generated in (".build/debug/Generated.swift", "vendor/SQLite.swift/.build/debug/Generated.swift"):
            self.write(generated, "let compiledPreviously = true\n")
            self.assertEqual(self.git("check-ignore", generated).strip(), generated)
        self.assertEqual(run().returncode, 0)

    def test_git_index_hidden_swift_edits_cannot_attest_head(self):
        run, receipt, profile, binary = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        artifacts = (receipt, profile, binary)
        before = [path.read_bytes() for path in artifacts]
        tracked = self.root / "Measure.swift"
        original = tracked.read_text()
        for flag in ("assume-unchanged", "skip-worktree"):
            self.git("update-index", f"--{flag}", "--", "Measure.swift")
            try:
                tracked.write_text("func measure() -> Int { 100 }\n", encoding="utf-8")
                self.assertEqual(self.git("status", "--porcelain", "--", "Measure.swift").strip(), "")
                self.assertEqual(self.git("diff", "HEAD", "--", "Measure.swift").strip(), "")
                for skip in ("0", "1"):
                    with self.subTest(flag=flag, skip=skip):
                        result = run(SKIP_TESTS=skip)
                        self.assert_unreportable_profile(result, "assume-unchanged/skip-worktree")
                        self.assertNotIn("swift test", result.stdout)
                        self.assertNotIn("llvm-cov export", result.stdout)
                        self.assertEqual([path.read_bytes() for path in artifacts], before)
            finally:
                tracked.write_text(original, encoding="utf-8")
                self.git("update-index", f"--no-{flag}", "--", "Measure.swift")
        self.assertEqual(run().returncode, 0)

    def test_receipt_without_current_checkout_proof_cannot_be_reused(self):
        run, receipt, *_ = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        proof = json.loads(receipt.read_text())
        for version in (2, 3):
            with self.subTest(version=version):
                proof["version"] = version
                receipt.write_text(json.dumps(proof, sort_keys=True) + "\n")
                self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        self.assertEqual(run().returncode, 0)

    def test_success_without_fresh_profile_invalidates_previous_receipt(self):
        run, receipt, *_ = self.provenance_fixture()
        self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
        self.assertTrue(receipt.exists())
        stale = run(SKIP_TESTS="0", FIXTURE_REFRESH="0")
        self.assert_unreportable_profile(stale, "Swift не записал новый профиль покрытия")
        self.assertNotIn("llvm-cov export", stale.stdout)
        self.assertFalse(receipt.exists())
        self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")

    def test_artifact_changed_during_export_never_prints_a_percentage(self):
        run, receipt, profile, binary = self.provenance_fixture()
        for file in (profile, binary):
            with self.subTest(file=file.name):
                self.assertEqual(run(SKIP_TESTS="0").returncode, 0)
                replaced = run(FIXTURE_REPLACE_ARTIFACT=str(file))
                self.assert_unreportable_profile(replaced, "изменился во время проверки")
                self.assertIn("llvm-cov export", replaced.stdout)
                self.assertTrue(receipt.exists())
                self.assert_unreportable_profile(run(), "Профиль покрытия не подтверждён")

    def test_concurrent_reports_cannot_mix_different_base_diffs(self):
        original = "func sample(_ flag: Bool) -> Int {\n    if flag { return 9 }\n    return 19\n}\n"
        measured = self.write("Measure.swift", original)
        self.commit()
        older_base = self.git("rev-parse", "HEAD").strip()
        measured.write_text(original.replace("return 19", "return 20"))
        self.commit()
        newer_base = self.git("rev-parse", "HEAD").strip()
        measured.write_text(measured.read_text().replace("return 9", "return 10"))
        self.commit()
        wrapper, env = self.wrapper_fixture(f"SF:{measured}\nDA:2,1\nDA:3,0\nLF:2\nLH:1\nend_of_record\n")
        # Hold A just before its parser opens change.diff. Both runs use the
        # same genuine Git worktree and profile receipt; only their bases differ.
        barrier = self.write("fixtures/barrier.py", (
            "from pathlib import Path\nimport sys, time\n"
            "entered, release = map(Path, sys.argv[1:])\n"
            "entered.touch()\n"
            "deadline = time.monotonic() + 15\n"
            "while not release.exists():\n"
            "    if time.monotonic() >= deadline: sys.exit('test barrier timed out')\n"
            "    time.sleep(0.01)\n"
        ))
        shim = self.write("fixtures/python3", (
            '#!/bin/bash\n'
            'if [[ "$1" == */scripts/diff_coverage.py && "${FIXTURE_HOLD:-0}" == "1" ]]; then\n'
            '    "$FIXTURE_PYTHON" "$FIXTURE_BARRIER" "$FIXTURE_ENTERED" "$FIXTURE_RELEASE" || exit 92\n'
            'fi\n'
            'exec "$FIXTURE_PYTHON" "$@"\n'
        ))
        shim.chmod(0o755)
        entered = self.root / "entered"
        release = self.root / "release"
        env.update({
            "FIXTURE_PYTHON": sys.executable, "FIXTURE_BARRIER": str(barrier),
            "FIXTURE_ENTERED": str(entered), "FIXTURE_RELEASE": str(release),
        })

        def run_newer():
            return subprocess.run(
                ["bash", str(wrapper), newer_base], capture_output=True, text=True,
                env={**env, "FIXTURE_HOLD": "0"}, timeout=10, check=False,
            )

        with subprocess.Popen(
            ["bash", str(wrapper), older_base], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, env={**env, "FIXTURE_HOLD": "1"},
        ) as older:
            try:
                deadline = time.monotonic() + 8
                while not entered.exists() and older.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(entered.exists(), "Older-base report did not reach its parser")
                newer = run_newer()
            finally:
                release.touch()
                stdout, stderr = older.communicate(timeout=10)
            self.assertEqual(older.returncode, 1, stdout + stderr + newer.stdout + newer.stderr)
        self.assertIn("50.0% изменённых строк (порог 95%)", stdout)
        self.assertIn("без покрытия: 3", stdout)
        self.assertEqual(newer.returncode, 1, newer.stdout + newer.stderr)
        self.assertIn("уже выполняется проверка покрытия", newer.stderr)
        self.assertNotIn("llvm-cov export", newer.stdout)

        # The advisory lock releases when the owning invocation finishes.
        retried = run_newer()
        self.assertEqual(retried.returncode, 0, retried.stdout + retried.stderr)
        self.assertIn("100.0% изменённых строк (порог 95%)", retried.stdout)

    def test_coverage_cleans_only_registered_fixtures_and_preserves_primary_failure(self):
        import plistlib

        source = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.commit()
        wrapper, env = self.wrapper_fixture(f"SF:{source}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n")
        cleanup = Path(__file__).with_name("finish_test_defaults.py").read_text()
        self.write("scripts/cleanup_impl.py", cleanup)
        self.write(
            "scripts/finish_test_defaults.py",
            "import os, sys\n"
            "from pathlib import Path\n"
            "from cleanup_impl import finish\n"
            "folder = Path(sys.argv[1])\n"
            "assert set(x.name for x in folder.iterdir()) == {os.environ['FIXTURE_DOMAIN']}\n"
            "Path(os.environ['FIXTURE_CLEANED']).write_text(str(folder))\n"
            "sys.exit(31 if finish(folder, Path(os.environ['FIXTURE_PREFERENCES'])) else 0)\n",
        )
        probe = self.root / "fixtures/swift"
        probe.rename(self.root / "fixtures/swift-original")
        probe.write_text(
            '#!/bin/bash\n'
            'case "$*" in\n'
            '  "test --enable-code-coverage")\n'
            '    [[ -d "$MYCODER_DEFAULTS_MANIFEST" ]] || exit 98\n'
            '    touch "$MYCODER_DEFAULTS_MANIFEST/$FIXTURE_DOMAIN" || exit 99\n'
            '    exec "$PWD/fixtures/swift-original" "$@" ;;\n'
            '  "test --show-codecov-path")\n'
            '    [[ -z "${MYCODER_DEFAULTS_MANIFEST:-}" ]] || exit 97\n'
            '    exec "$PWD/fixtures/swift-original" "$@" ;;\n'
            'esac\nexit 96\n'
        )
        probe.chmod(0o755)
        domain = "com.mycoder.tests.coverage.00000000-0000-0000-0000-000000000001"
        neighbor = "com.mycoder.tests.neighbor.00000000-0000-0000-0000-000000000002"
        preferences = self.root / "fixtures/preferences"
        preferences.mkdir()
        foreign = preferences / (neighbor + ".plist")
        foreign.write_bytes(plistlib.dumps({}))
        registered = preferences / (domain + ".plist")
        cleaned = self.root / "fixtures/cleaned.txt"
        env.pop("MYCODER_DEFAULTS_MANIFEST", None)
        for test_status, contents, skip, expected in (
            (0, {}, False, 0),
            (0, {}, True, 0),
            (23, {"sentinel": True}, False, 23),
            (0, {"sentinel": True}, False, 31),
        ):
            with self.subTest(test_status=test_status, contents=contents, skip=skip):
                cleaned.unlink(missing_ok=True)
                fixture_bytes = plistlib.dumps(contents)
                registered.write_bytes(fixture_bytes)
                result = subprocess.run(
                    ["bash", str(wrapper), base], check=False, capture_output=True, text=True,
                    env={
                        **env, "SKIP_TESTS": "1" if skip else "0",
                        "FIXTURE_PREFERENCES": str(preferences), "FIXTURE_DOMAIN": domain,
                        "FIXTURE_CLEANED": str(cleaned), "FIXTURE_TEST_STATUS": str(test_status),
                    },
                )
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertEqual("100.0%" in result.stdout, expected == 0)
                self.assertEqual("llvm-cov export" in result.stdout, expected == 0)
                self.assertEqual(cleaned.exists(), not skip)
                if not skip:
                    self.assertFalse(Path(cleaned.read_text()).exists())
                if contents or skip:
                    self.assertEqual(registered.read_bytes(), fixture_bytes)
                else:
                    self.assertFalse(registered.exists())
                self.assertEqual(foreign.read_bytes(), plistlib.dumps({}))

    def test_coverage_width_is_limited_only_on_verified_hosted_swift(self):
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measure.swift", "let added = 1\n")
        self.commit()
        wrapper, env = self.wrapper_fixture("unused\n")
        self.write("scripts/finish_test_defaults.py", "# Cleaner is covered by the adjacent fixture.\n")
        probe = self.root / "fixtures/swift"
        probe.write_text(
            '#!/bin/bash\n'
            'case "$*" in\n'
            '  "test --show-codecov-path") printf "%s\\n" "$FIXTURE_JSON" ;;\n'
            '  "--version") printf "toolchain probe\\n" >&2; printf "%s\\n" "$FIXTURE_VERSION" ;;\n'
            '  "test --enable-code-coverage")\n'
            '    printf "exact coverage command; width=%s\\n" '
            '"${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-unset}"\n'
            '    printf "%s\\n" "$*" > "$FIXTURE_COMMAND"\n'
            '    exit 37 ;;\n'
            '  *) exit 98 ;;\n'
            'esac\n'
        )
        probe.chmod(0o755)
        observed = self.root / "fixtures/command"
        env.pop("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH", None)
        hosted = {
            **env, "SKIP_TESTS": "0", "GITHUB_ACTIONS": "true", "RUNNER_OS": "macOS",
            "RUNNER_ARCH": "ARM64", "RUNNER_ENVIRONMENT": "github-hosted",
            "FIXTURE_VERSION": "Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101)",
            "FIXTURE_COMMAND": str(observed),
        }
        for overrides, width in (
            ({}, "2"),
            ({"FIXTURE_VERSION": "Apple Swift version 6.3.4 (future)"}, "unset"),
            ({"FIXTURE_VERSION": "Swift version 6.3.3 (Linux)"}, "unset"),
            ({"RUNNER_ENVIRONMENT": "self-hosted"}, "unset"),
            ({"RUNNER_ARCH": "X64"}, "unset"),
            ({"RUNNER_OS": "Linux"}, "unset"),
            ({"GITHUB_ACTIONS": "false"}, "unset"),
        ):
            with self.subTest(overrides=overrides):
                observed.unlink(missing_ok=True)
                result = subprocess.run(
                    ["bash", str(wrapper), base], check=False, capture_output=True, text=True,
                    env={**hosted, **overrides},
                )
                self.assertEqual(result.returncode, 37, result.stdout + result.stderr)
                self.assertEqual(observed.read_text(), "test --enable-code-coverage\n")
                self.assertIn(f"exact coverage command; width={width}", result.stdout)
                self.assertNotIn("llvm-cov export", result.stdout)

    def test_coverage_rejects_swift_not_in_the_reported_commit(self):
        measured = self.write("Sources/Measured.swift", OLD_SWIFT)
        original_tests = "let checksNegativeBranch = false\n"
        changed_tests = "let checksNegativeBranch = true\n"
        self.write("Tests/TrackedTests.swift", original_tests)
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Sources/Measured.swift", NEW_SWIFT)
        self.commit()
        # The deliberately all-covered fixture must not be used to certify
        # the commit when SwiftPM could have compiled unrelated local code.
        lcov = f"SF:{measured}\nDA:5,1\nDA:6,1\nLF:2\nLH:2\nend_of_record\n"
        wrapper, env = self.wrapper_fixture(lcov)

        def run():
            return subprocess.run(
                ["bash", str(wrapper), base], check=False, capture_output=True, text=True, env=env,
            )

        self.write("notes.md", "Local non-Swift edit does not change the Swift build.\n")
        self.assertIn("100.0% изменённых строк (порог 95%)", run().stdout)
        self.write("Tests/TrackedTests.swift", changed_tests)
        for stage in (False, True):
            with self.subTest(staged=stage):
                if stage:
                    self.git("add", "--", "Tests/TrackedTests.swift")
                result = run()
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("не совпадают с коммитом", result.stderr)
                self.assertNotIn("изменённых строк (порог", result.stdout)
                self.assertNotIn("llvm-cov export", result.stdout)
        self.write("Tests/TrackedTests.swift", original_tests)
        self.git("add", "--", "Tests/TrackedTests.swift")
        self.write("Tests/UntrackedTests.swift", changed_tests)
        untracked = run()
        self.assertEqual(untracked.returncode, 1, untracked.stdout + untracked.stderr)
        self.assertIn("неотслеживаемые файлы Swift", untracked.stderr)
        self.assertNotIn("изменённых строк (порог", untracked.stdout)
        self.assertNotIn("llvm-cov export", untracked.stdout)

    def test_coverage_rejects_a_commit_switch_during_profile_lookup(self):
        source = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.commit()
        wrapper, env = self.wrapper_fixture(f"SF:{source}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n")
        self.write(
            "fixtures/swift",
            '#!/bin/bash\n'
            'set -e\n'
            '[[ "$*" == "test --show-codecov-path" ]] || exit 98\n'
            'git commit --allow-empty -qm switch-revision\n'
            'printf "%s\\n" "$FIXTURE_JSON"\n',
        )
        result = subprocess.run(
            ["bash", str(wrapper), base], check=False, capture_output=True, text=True, env=env,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("HEAD изменился", result.stderr)
        self.assertNotIn("llvm-cov export", result.stdout)
        self.assertNotIn("изменённых строк (порог", result.stdout)

    def test_coverage_path_lookup_failure_does_not_use_existing_products(self):
        source = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.commit()
        wrapper, env = self.wrapper_fixture(f"SF:{source}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n")
        for status, emits_path in (("0", True), ("71", True), ("71", False), ("0", False)):
            with self.subTest(probe_status=status, emits_path=emits_path):
                report = subprocess.run(
                    ["bash", str(wrapper), base], check=False, capture_output=True, text=True,
                    env={
                        **env, "FIXTURE_PROBE_STATUS": status,
                        "FIXTURE_JSON": env["FIXTURE_JSON"] if emits_path else "",
                    },
                )
                if status == "0" and emits_path:
                    self.assertEqual(report.returncode, 0, report.stdout + report.stderr)
                    self.assertIn("100.0%", report.stdout)
                else:
                    self.assertEqual(report.returncode, 1, report.stdout + report.stderr)
                    self.assertIn("Не удалось определить путь", report.stderr)
                    self.assertNotIn("%", report.stdout)
                    self.assertNotIn("llvm-cov export", report.stdout)

    def test_native_gate_distinguishes_omitted_instrumented_record_from_no_code(self):
        measured = self.write("Measured.swift", "func measure() -> Int { 0 }\n")
        other = self.write("Unchanged.swift", "func other() -> Int { 2 }\n")
        self.write("Declaration.swift", "typealias Declaration = Int\n")
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Measured.swift", "func measure() -> Int { 1 }\n")
        self.write("Declaration.swift", "typealias Declaration = UInt\n")
        self.commit()

        def summary(file):
            return {"filename": str(file), "summary": {"lines": {"count": 1}}}

        native_summary = self.write("fixtures/summary.json", json.dumps({
            "type": "llvm.coverage.json.export",
            "data": [{"files": [summary(measured), summary(other)]}],
        }))
        unchanged = f"SF:{other}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n"
        wrapper, env = self.wrapper_fixture(unchanged)
        env["FIXTURE_LLVM_SUMMARY"] = str(native_summary)

        def run(**overrides):
            return subprocess.run(
                ["bash", str(wrapper), base], check=False, capture_output=True, text=True,
                env={**env, **overrides},
            )

        dropped = run()
        self.assertEqual(dropped.returncode, 2, dropped.stdout + dropped.stderr)
        self.assertNotIn("изменённых строк (порог", dropped.stdout)
        self.assertIn("нет записей SF для инструментированных файлов: Measured.swift", dropped.stderr)
        self.assertNotIn("Declaration.swift", dropped.stderr)

        for hits, status, percentage in ((0, 1, "0.0%"), (1, 0, "100.0%")):
            with self.subTest(hits=hits):
                record = f"SF:{measured}\nDA:1,{hits}\nLF:1\nLH:{hits}\nend_of_record\n"
                Path(env["FIXTURE_LCOV"]).write_text(unchanged + record, encoding="utf-8")
                result = run()
                self.assertEqual(result.returncode, status, result.stdout + result.stderr)
                self.assertIn(f"{percentage} изменённых строк (порог 95%)", result.stdout)
                self.assertIn("Declaration.swift: нет данных покрытия", result.stdout)

        failed_summary = run(FIXTURE_LLVM_SUMMARY_STATUS="71")
        self.assertEqual(failed_summary.returncode, 2, failed_summary.stdout + failed_summary.stderr)
        self.assertIn("не удалось сверить", failed_summary.stderr)
        native_summary.write_text("not JSON", encoding="utf-8")
        corrupt_summary = run()
        self.assertEqual(corrupt_summary.returncode, 2, corrupt_summary.stdout + corrupt_summary.stderr)
        self.assertIn("не удалось сверить", corrupt_summary.stderr)

    def assert_wrapper_measures_source_with_git_presentation(self, ordinary_diff):
        old = "func sample(_ flag: Bool) -> Int {\n    if flag { return 10 }\n    return 20\n}\n"
        source = self.write("Sources/Fixture.swift", old)
        self.commit()
        base = self.git("rev-parse", "HEAD").strip()
        self.write("Sources/Fixture.swift", old.replace("return 10", "return 11").replace("return 20", "return 22"))
        self.commit()
        ordinary_diff(self.git("diff", "--unified=0", base, "HEAD", "--", "Sources/Fixture.swift"))
        low = f"SF:{source}\nDA:2,1\nDA:3,0\nLF:2\nLH:1\nend_of_record\n"
        wrapper, env = self.wrapper_fixture(low)

        def run():
            return subprocess.run(
                ["bash", str(wrapper), base], check=False, capture_output=True, text=True, env=env,
            )

        result = run()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("50.0% изменённых строк (порог 95%)", result.stdout)
        self.assertIn("Sources/Fixture.swift: 1/2", result.stdout)
        self.assertIn("без покрытия: 3", result.stdout)
        Path(env["FIXTURE_LCOV"]).write_text(low.replace("DA:3,0", "DA:3,1").replace("LH:1", "LH:2"),
                                            encoding="utf-8")
        covered = run()
        self.assertEqual(covered.returncode, 0, covered.stdout + covered.stderr)
        self.assertIn("Sources/Fixture.swift: 2/2", covered.stdout)

    def test_binary_diff_attribute_does_not_hide_uncovered_swift(self):
        self.write(".gitattributes", "Sources/*.swift -diff\n")
        self.assert_wrapper_measures_source_with_git_presentation(
            lambda diff: self.assertIn("Binary files", diff),
        )

    def test_color_and_no_prefix_do_not_hide_uncovered_swift(self):
        self.git("config", "color.ui", "always")
        self.git("config", "diff.noprefix", "true")
        self.assert_wrapper_measures_source_with_git_presentation(
            lambda diff: self.assertIn("\x1b[", diff),
        )

    def test_textconv_does_not_hide_uncovered_swift(self):
        self.write(".gitattributes", "Sources/*.swift diff=fixture\n")
        self.git("config", "diff.fixture.textconv", "true")
        self.assert_wrapper_measures_source_with_git_presentation(
            lambda diff: self.assertEqual(diff, ""),
        )

    def test_lcov_reports_missing_file_without_changing_the_gate(self):
        other = self.write("Unchanged.swift", "func number() -> Int { 4 }\n")
        measured = self.write("Measure.swift", "func measure() -> Int { 0 }\n")
        self.write("Declarations.swift", "typealias Fixture = Int\n")
        self.commit()
        self.write("Declarations.swift", "typealias Fixture = Int32\n")
        self.write("Measure.swift", "func measure() -> Int { 1 }\n")
        self.git("add", ".")
        diff = self.diff()
        for lcov in (f"SF:{other}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n",
                     f"SF:{other}\nDA:1,1,example_checksum\nend_of_record\n"):
            with self.subTest(lcov=lcov):
                report = self.report(diff, lcov)
                self.assertEqual(report.returncode, 0, report.stdout + report.stderr)
                self.assertIn("100.0% изменённых строк (порог 95%)", report.stdout)
                self.assertIn("Declarations.swift: нет данных покрытия в LCOV", report.stdout)
        mixed = self.report(
            diff, f"SF:{other}\nDA:1,1\nend_of_record\nSF:{measured}\nDA:1,0\nLF:1\nLH:0\nend_of_record\n"
        )
        self.assertEqual(mixed.returncode, 1, mixed.stdout + mixed.stderr)
        self.assertIn("0.0% изменённых строк (порог 95%)", mixed.stdout)
        self.assertIn("Declarations.swift: нет данных покрытия в LCOV", mixed.stdout)
        self.assertIn("Measure.swift: 0/1", mixed.stdout)
        self.assertIn("без покрытия: 1", mixed.stdout)

    def test_complete_empty_record_is_not_a_missing_file(self):
        changed = self.write("Declarations.swift", "typealias Fixture = Int\n")
        self.commit()
        self.write("Declarations.swift", "typealias Fixture = Int32\n")
        self.git("add", ".")
        report = self.report(self.diff(), f"SF:{changed}\nLF:0\nLH:0\nend_of_record\n")
        self.assertEqual(report.returncode, 0, report.stdout + report.stderr)
        self.assertEqual(report.stdout.splitlines(), [
            "diff-coverage: 100.0% изменённых строк (порог 95%)",
        ])


if __name__ == "__main__":
    unittest.main()
