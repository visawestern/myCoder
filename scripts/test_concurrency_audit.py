#!/usr/bin/env python3
"""Exercise the concurrency audit with a fake compiler in an isolated checkout."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("concurrency-audit.sh")
TARGETS = [
    "MyCoderCore", "MyCoderStorage", "MyCoderServicesLogging",
    "MyCoderServicesExecution", "MyCoderServices", "MyCoderUI", "myCoder",
]
MANIFEST_TARGETS = [
    {"name": "MyCoderCore", "type": "regular", "path": "myCoder/Sources/Core"},
    {"name": "NewCoreTests", "type": "test", "path": "alternate/Tests"},
    {"name": "ManualFixture", "type": "test"},
]
FAKE_SWIFT = r"""#!/bin/bash
set -eu
if [[ "$1" == package && "$*" == *dump-package* ]]; then
    [[ -z "${MYCODER_SCOPED_TEST_TARGET+x}" && -z "${MYCODER_INCREMENTAL_RELEASE+x}" ]]
    if [[ "$AUDIT_CASE" == gate_bad_manifest ]]; then
        echo "error: broken manifest fixture" >&2
        exit 1
    fi
    if [[ "$AUDIT_CASE" == gate_manifest_warning ]]; then
        echo "warning: malformed export" >&2
    fi
    printf '%s\n' "$AUDIT_MANIFEST"
    exit 0
fi
args="$*"
while [[ "$1" != --target ]]; do shift; done
target="$2"
if [[ "$AUDIT_CASE" == gate_* && "$AUDIT_CASE" != gate_no_compiler ]]; then
    # Capture stdout in the same shape as the SwiftPM verbose driver.
    case "$AUDIT_CASE:$target" in
        gate_mixed_mode:NewCoreTests) mode=5 ;;
        *) mode=6 ;;
    esac
    printf '%s\n' "\"/fixture path/swiftc\" -module-name $target -swift-version $mode"
    if [[ "$AUDIT_CASE" == gate_conflicting_mode && "$target" == NewCoreTests ]]; then
        printf '%s\n' "/fixture/swiftc -module-name $target -swift-version 6 -swift-version 5"
    fi
fi
printf '%s: %s\n' "$target" "$args" >> "$AUDIT_TRACE"
if [[ "$AUDIT_CASE" == missing ]]; then
    echo "swift: command not found" >&2
    exit 127
fi
if [[ "$AUDIT_CASE" == global && "$target" == MyCoderCore ]]; then
    echo "error: Invalid manifest (fixture)" >&2
    exit 1
fi
if [[ "$AUDIT_CASE" == target && "$target" == MyCoderStorage ]]; then
    printf '%s/myCoder/Sources/Storage/Fixture.swift:7:9: error: fixture isolation error\n' "$PWD" >&2
    exit 1
fi
if [[ "$target" == MyCoderUI ]]; then
    printf '%s/myCoder/Sources/UILayer/Fixture.swift:9:4: warning: fixture warning\n' "$PWD" >&2
fi
if [[ "$AUDIT_CASE" == gate_manifest_trace* && "$target" == MyCoderCore ]]; then
    printf '%s\n' "warning: 'fixture': /toolchain/swift-frontend -frontend -c -primary-file \"$PWD/Package.swift\" -package-description-version 6.0.0 -module-name main -o /tmp/Fixture.o"
    if [[ "$AUDIT_CASE" == gate_manifest_trace_with_warning ]]; then
        printf '%s\n' "$PWD/Package.swift:3:1: warning: genuine manifest warning"
    fi
fi
if [[ "$AUDIT_CASE" == gate_warning && "$target" == NewCoreTests ]]; then
    echo "warning: dependency emitted a warning without failing" >&2
fi
if [[ "$AUDIT_CASE" == gate_test_error && "$target" == NewCoreTests ]]; then
    printf '%s/alternate/Tests/Fixture.swift:2:3: error: Swift 6 fixture error\n' "$PWD" >&2
    exit 1
fi

"""


class ConcurrencyAuditTests(unittest.TestCase):
    def run_audit(self, scenario, *arguments):
        with tempfile.TemporaryDirectory(prefix="audit [path] ") as name:
            root = Path(name)
            scripts = root / "scripts"
            scripts.mkdir()
            script = scripts / SCRIPT.name
            shutil.copyfile(SCRIPT, script)
            tools = root / "bin"
            tools.mkdir()
            swift = tools / "swift"
            swift.write_text(FAKE_SWIFT, encoding="utf-8")
            swift.chmod(0o755)
            git = tools / "git"
            git.write_text("#!/bin/bash\nprintf 'abcdef0\\n'\n", encoding="utf-8")
            git.chmod(0o755)
            trace = root / "trace.txt"
            env = {
                **os.environ,
                "PATH": str(tools) + os.pathsep + os.environ["PATH"],
                "AUDIT_CASE": scenario,
                "AUDIT_TRACE": str(trace),
                "AUDIT_MANIFEST": json.dumps({
                    "targets": MANIFEST_TARGETS[:1] if scenario == "gate_no_tests" else MANIFEST_TARGETS,
                }),
                "MYCODER_SCOPED_TEST_TARGET": "DoNotLeaveEnabled",
                "MYCODER_INCREMENTAL_RELEASE": "1",
            }
            result = subprocess.run(
                ["bash", str(script), *arguments],
                cwd=root, env=env, text=True, capture_output=True, timeout=15,
            )
            output = root / "docs/fixes/concurrency-audit"
            reports = {file.name: file.read_text(encoding="utf-8") for file in output.iterdir()}
            calls = trace.read_text(encoding="utf-8").splitlines() if trace.exists() else []
            expected = TARGETS
            if "--gate" in arguments:
                rejected_graph = scenario in ("gate_bad_manifest", "gate_no_tests", "gate_manifest_warning")
                expected = [] if rejected_graph else [target["name"] for target in MANIFEST_TARGETS]
            self.assertEqual([call.split(":", 1)[0] for call in calls], expected)
            if "--gate" in arguments:
                self.assertTrue(all("mycoder-concurrency." in call for call in calls))
            else:
                self.assertTrue(all("--scratch-path .build-concurrency-audit" in call for call in calls))
            return result, reports, calls

    def test_a_failed_target_does_not_hide_the_error_or_skip_later_targets(self):
        result, reports, _ = self.run_audit("target")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MyCoderStorage: build status 1, warnings 0, errors 1", reports["summary.txt"])
        self.assertIn("myCoder/Sources/Storage/Fixture.swift:7:9: error: fixture isolation error",
                      reports["MyCoderStorage.log"])
        self.assertIn("myCoder: build status 0, warnings 0, errors 0", reports["summary.txt"])

    def test_a_global_build_failure_has_its_diagnostic(self):
        result, reports, _ = self.run_audit("global")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MyCoderCore: build status 1, warnings 0, errors 0", reports["summary.txt"])
        self.assertIn("Invalid manifest (fixture)", reports["MyCoderCore.log"])

    def test_missing_compiler_is_not_reported_as_clean(self):
        result, reports, _ = self.run_audit("missing")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MyCoderCore: build status 127, warnings 0, errors 0", reports["summary.txt"])
        self.assertIn("swift: command not found", reports["MyCoderCore.log"])

    def test_success_preserves_report_and_requested_swift_mode(self):
        result, reports, calls = self.run_audit("success", "--swift6")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Concurrency audit (strict-concurrency=complete, swift-version 6)", reports["summary.txt"])
        self.assertIn("Commit: abcdef0", reports["summary.txt"])
        self.assertIn("MyCoderUI: build status 0, warnings 1, errors 0", reports["summary.txt"])
        self.assertEqual(reports["MyCoderUI.log"], "myCoder/Sources/UILayer/Fixture.swift:9:4: warning: fixture warning\n")
        self.assertTrue(all("-Xswiftc -strict-concurrency=complete -Xswiftc -swift-version -Xswiftc 6" in call
                            for call in calls))

    def test_gate_uses_the_manifest_including_new_test_targets(self):
        result, reports, calls = self.run_audit("gate_success", "--gate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("manifest Swift 6, warnings-as-errors, all manifest targets", reports["summary.txt"])
        self.assertEqual(reports["compiler-modes.txt"].splitlines(), [
            f"{target['name']}: actual swiftc mode 6" for target in MANIFEST_TARGETS
        ])
        self.assertIn("ManualFixture: build status 0", reports["summary.txt"])
        self.assertTrue(all("-v -Xswiftc -warnings-as-errors" in call
                            and "-Xswiftc -swift-version" not in call for call in calls))

    def test_gate_rejects_swift_five_even_when_every_build_exits_zero(self):
        result, reports, _ = self.run_audit("gate_mixed_mode", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NewCoreTests: cannot confirm Swift 6 (actual swiftc modes: 5)",
                      reports["compiler-modes.txt"])
        self.assertIn("ManualFixture: actual swiftc mode 6", reports["compiler-modes.txt"])

    def test_gate_fails_closed_if_a_verbose_build_does_not_show_compiler_commands(self):
        result, reports, _ = self.run_audit("gate_no_compiler", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(reports["compiler-modes.txt"].count("no invocation"), len(MANIFEST_TARGETS))

    def test_gate_rejects_conflicting_overrides(self):
        result, reports, _ = self.run_audit("gate_conflicting_mode", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("actual swiftc modes: 6, 6 5", reports["compiler-modes.txt"])

    def test_gate_accepts_manifest_driver_trace_without_warning_diagnostics(self):
        result, reports, _ = self.run_audit("gate_manifest_trace", "--gate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(reports["MyCoderCore.log"], "")
        self.assertIn("MyCoderCore: actual swiftc mode 6", reports["compiler-modes.txt"])

    def test_gate_distinguishes_manifest_trace_from_a_real_manifest_warning(self):
        result, reports, _ = self.run_audit("gate_manifest_trace_with_warning", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("genuine manifest warning", reports["MyCoderCore.log"])
        self.assertNotIn("swift-frontend", reports["MyCoderCore.log"])

    def test_gate_does_not_treat_an_exit_zero_dependency_warning_as_clean(self):
        result, reports, _ = self.run_audit("gate_warning", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("strict gate rejected build warnings", reports["summary.txt"])
        self.assertIn("dependency emitted a warning without failing", reports["NewCoreTests.log"])

    def test_gate_keeps_building_other_targets_after_a_test_compile_error(self):
        result, reports, _ = self.run_audit("gate_test_error", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("alternate/Tests/Fixture.swift:2:3: error: Swift 6 fixture error",
                      reports["NewCoreTests.log"])
        self.assertIn("ManualFixture: build status 0", reports["summary.txt"])

    def test_gate_rejects_a_manifest_with_no_test_targets(self):
        result, reports, _ = self.run_audit("gate_no_tests", "--gate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no test targets", reports["manifest.log"])

    def test_gate_preserves_manifest_errors_and_warnings(self):
        for scenario, diagnostic in [
            ("gate_bad_manifest", "broken manifest fixture"),
            ("gate_manifest_warning", "malformed export"),
        ]:
            with self.subTest(scenario=scenario):
                result, reports, _ = self.run_audit(scenario, "--gate")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnostic, reports["manifest.log"])


if __name__ == "__main__":
    unittest.main()
