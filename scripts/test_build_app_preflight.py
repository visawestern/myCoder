#!/usr/bin/env python3
"""Verify that release-script validation never starts Swift work."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


DRIVER = Path(__file__).resolve().parents[1] / "build-app.sh"
MOCK_SWIFT = """#!/bin/bash
printf '%s\\t' "$@" >> "$SWIFT_TRACE"
printf '\\n' >> "$SWIFT_TRACE"
case "$1" in
    run) exit "$MOCK_LINT_STATUS" ;;
    build) exit 91 ;;  # Stop before packaging; the exact invocation was recorded.
    *) exit 99 ;;
esac
"""
MOCK_PLIST_BUDDY = """#!/bin/bash
case "$2" in
    "Print :CFBundleShortVersionString") echo 2.119.30 ;;
    "Print :CFBundleVersion") echo 147 ;;
    *) exit 99 ;;
esac
"""


class ReleaseScriptPreflightTests(unittest.TestCase):
    def run_script(self, *arguments, platform="Darwin", missing_tool=False, lint_status=0):
        with tempfile.TemporaryDirectory(prefix="mycoder release preflight ") as directory:
            root = Path(directory)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            tools = {
                "swift": MOCK_SWIFT,
                "uname": '#!/bin/bash\nprintf "%s\\n" "$MOCK_PLATFORM"\n',
                "xcodebuild": "#!/bin/bash\nexit 0\n",
            }
            if not missing_tool:
                tools["PlistBuddy"] = MOCK_PLIST_BUDDY
            for name, body in tools.items():
                tool = bin_dir / name
                tool.write_text(body, encoding="utf-8")
                tool.chmod(0o755)
            script = root / DRIVER.name
            # Replace only the system-absolute path, using a safely quoted fixture path.
            plist = shlex.quote(str(bin_dir / "PlistBuddy"))
            script.write_text(
                DRIVER.read_text(encoding="utf-8").replace("/usr/libexec/PlistBuddy", plist),
                encoding="utf-8",
            )
            trace = root / "swift-trace"
            env = {
                **os.environ,
                "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
                "SWIFT_TRACE": str(trace), "MOCK_PLATFORM": platform,
                "MOCK_LINT_STATUS": str(lint_status), "MYCODER_BUILD_JOBS": "7",
                "MYCODER_DISABLE_SPM_SANDBOX": "0",
            }
            result = subprocess.run(
                ["bash", str(script), *arguments], env=env, cwd=root,
                capture_output=True, text=True, timeout=10,
            )
            calls = [line.rstrip("\t").split("\t") for line in trace.read_text().splitlines()] if trace.exists() else []
            return result, calls

    def test_invalid_options_are_rejected_without_swift(self):
        for arguments in (("--jobs", "12"), ("--help",), ("--bump", "invalid")):
            with self.subTest(arguments=arguments):
                result, calls = self.run_script(*arguments, lint_status=77)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertFalse(calls)

    def test_wrong_platform_and_missing_toolchain_never_start_lint(self):
        for options in ({"platform": "Linux"}, {"missing_tool": True}):
            with self.subTest(options=options):
                result, calls = self.run_script("--no-bump", **options)
                self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
                self.assertFalse(calls)

    def test_valid_flags_keep_lint_once_before_the_same_release_command(self):
        for flags, jobs, opt in (((), "1", "-Onone"), (("--parallel",), "7", "-O")):
            with self.subTest(flags=flags):
                result, calls = self.run_script("--no-bump", *flags)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)  # Mock release failure.
                self.assertIn("No version bump", result.stdout)
                self.assertIn("BUILD FAILED for x86_64-apple-macosx", result.stdout)
                self.assertEqual(calls, [
                    ["run", "--disable-sandbox", "mycoder-lint"],
                    ["build", "-c", "release", "--product", "myCoder", "--triple", "x86_64-apple-macosx",
                     "--jobs", jobs, "-Xswiftc", "-no-whole-module-optimization", "-Xswiftc", opt],
                ])

    def test_lint_failure_still_prevents_release(self):
        result, calls = self.run_script("--no-bump", lint_status=77)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Coding-standards lint failed", result.stdout)
        self.assertEqual(calls, [["run", "--disable-sandbox", "mycoder-lint"]])


if __name__ == "__main__":
    unittest.main()
