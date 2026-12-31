#!/usr/bin/env python3
"""Exercise release preflight and packaging with an offline stub toolchain."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest


DRIVER = Path(__file__).resolve().parents[1] / "build-app.sh"
MOCK_SWIFT = """#!/bin/bash
printf '%s\\t' "$@" >> "$SWIFT_TRACE"
printf '\\n' >> "$SWIFT_TRACE"
case "$1" in
    run)
        [ -z "${MYCODER_INCREMENTAL_RELEASE:-}" ] || exit 97
        exit "$MOCK_LINT_STATUS" ;;
    build)
        [ "${MYCODER_INCREMENTAL_RELEASE:-}" = 1 ] || exit 98
        [ "$MOCK_BUILD_STATUS" -eq 0 ] || exit "$MOCK_BUILD_STATUS"
        scratch=".build"
        triple=""
        profile="standard"
        while (($#)); do
            case "$1" in
                --scratch-path) scratch="$2"; profile="incremental"; shift ;;
                --triple) triple="$2"; shift ;;
            esac
            shift
        done
        [ -n "$triple" ] || exit 92
        release="$scratch/$triple/release"
        bundle="$release/Fixture.bundle"
        mkdir -p "$bundle"
        printf '%s\n' "$profile:$triple" > "$release/myCoder"
        printf '%s\n' "$profile:asset" > "$bundle/probe.txt"
        if [ "$scratch" = .build ]; then
            ln -sfn "$triple/release" "$scratch/release"
        fi
        ;;
    *) exit 99 ;;
esac
"""
MOCK_LIPO = """#!/bin/bash
case "$1" in
    -archs)
        if [ "$MOCK_ARCH_OVERRIDE" = 1 ]; then
            printf '%s\\n' "$MOCK_ARCH_OUTPUT"
            exit "$MOCK_ARCH_STATUS"
        fi
        if grep -q ':arm64-apple-macosx$' "$2"; then
            printf 'x86_64 arm64\\n'
        else
            printf 'x86_64\\n'
        fi
        ;;
    -create)
        [ "$4" = "-output" ] || exit 92
        cat "$2" "$3" > "$5"
        ;;
    *) exit 99 ;;
esac
"""
MOCK_CODESIGN = """#!/bin/bash
printf '%s\\t' "$@" >> "$SIGN_TRACE"
printf '\\n' >> "$SIGN_TRACE"
for bundle do :; done
case "$1" in
    --force|--verify) test -x "$bundle/Contents/MacOS/myCoder" ;;
    *) exit 99 ;;
esac
"""
MOCK_PLIST_BUDDY = """#!/bin/bash
case "$2" in
    "Print :CFBundleShortVersionString") echo 2.119.30 ;;
    "Print :CFBundleVersion") echo 147 ;;
    "Set :CFBundleShortVersionString "*|"Set :CFBundleVersion "*)
        printf '%s\\n' "$2" >> "$PLIST_SET_TRACE"
        ;;
    *) exit 99 ;;
esac
"""


class ReleaseScriptPreflightTests(unittest.TestCase):
    def run_script(
        self, *arguments, platform="Darwin", missing_tool=False, lint_status=0, build_status=91,
        arch_probe=None, prior_bundle=False, build_jobs="7",
    ):
        with tempfile.TemporaryDirectory(prefix="mycoder release preflight ") as directory:
            root = Path(directory)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            tools = {
                "swift": MOCK_SWIFT,
                "uname": '#!/bin/bash\nprintf "%s\\n" "$MOCK_PLATFORM"\n',
                "xcodebuild": "#!/bin/bash\nexit 0\n",
                "lipo": MOCK_LIPO,
                "stat": "#!/bin/bash\nwc -c < \"$3\"\n",
                "codesign": MOCK_CODESIGN,
                "python3": '#!/bin/bash\nexec "$PYTHON" -I -S "$@"\n',
                "open": '#!/bin/bash\n: > "$OPEN_TRIPWIRE"\nexit 94\n',
                "security": '#!/bin/bash\n: > "$CREDENTIAL_TRIPWIRE"\nexit 95\n',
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
            # Use the production digest instead of stubbing away cache decisions.
            scripts = root / "scripts"
            scripts.mkdir()
            for helper in ("bundle_digest.py", "publish_app_bundle.py", "mycoder-ssh-rollback.sh"):
                shutil.copy2(DRIVER.parent / "scripts" / helper, scripts)
            trace = root / "swift-trace"
            sign_trace = root / "sign-trace"
            plist_set_trace = root / "plist-set-trace"
            open_tripwire = root / "open-tripwire"
            credential_tripwire = root / "credential-tripwire"
            resources = root / "myCoder" / "Resources"
            resources.mkdir(parents=True)
            (resources / "Info.plist").write_text("fixture plist")
            (resources / "AppIcon.icns").write_text("fixture icon")
            # A stale standard artifact must never be packaged by the opt-in profile.
            stale = root / ".build" / "x86_64-apple-macosx" / "release"
            stale.mkdir(parents=True)
            (stale / "myCoder").write_text("stale standard binary")
            (stale / "Stale.bundle").mkdir()
            if prior_bundle:
                previous = root / "myCoder.app" / "Contents"
                previous.mkdir(parents=True)
                (previous / "keep.txt").write_text("previous build")
            env = {
                # Do not inherit BASH_ENV, Python/user settings, credentials,
                # application flags or tool wrappers from the real caller.
                "PATH": str(bin_dir) + os.pathsep + "/usr/bin:/bin",
                "HOME": str(root), "TMPDIR": str(root), "PYTHON": sys.executable,
                "SWIFT_TRACE": str(trace), "MOCK_PLATFORM": platform,
                "MOCK_LINT_STATUS": str(lint_status), "MYCODER_BUILD_JOBS": build_jobs,
                "MOCK_BUILD_STATUS": str(build_status), "SIGN_TRACE": str(sign_trace),
                "OPEN_TRIPWIRE": str(open_tripwire), "CREDENTIAL_TRIPWIRE": str(credential_tripwire),
                "CODESIGN_IDENTITY": "Fixture identity",
                "MYCODER_DISABLE_SPM_SANDBOX": "0", "MYCODER_VERIFY_BUILD": "0",
                "MYCODER_INCREMENTAL_RELEASE": "stale",
                "MOCK_ARCH_OVERRIDE": "0" if arch_probe is None else "1",
                "MOCK_ARCH_OUTPUT": "" if arch_probe is None else arch_probe[0],
                "MOCK_ARCH_STATUS": "0" if arch_probe is None else str(arch_probe[1]),
                "PLIST_SET_TRACE": str(plist_set_trace),
            }
            result = subprocess.run(
                ["/bin/bash", str(script), *arguments], env=env, cwd=root,
                # Keep the offline subprocess bounded but tolerate concurrent
                # compiler load during an otherwise successful staged fixture.
                capture_output=True, text=True, timeout=60,
            )
            calls = [line.rstrip("\t").split("\t") for line in trace.read_text().splitlines()] if trace.exists() else []
            bundle = root / "myCoder.app" / "Contents"
            result.fixture_root = root
            result.bundle = {
                path.relative_to(bundle).as_posix(): path.read_text()
                for path in bundle.rglob("*") if path.is_file()
            }
            result.stale_bundle_leaked = (bundle / "Resources" / "Stale.bundle").exists()
            result.sign_calls = [
                line.rstrip("\t").split("\t") for line in sign_trace.read_text().splitlines()
            ] if sign_trace.exists() else []
            result.version_written = plist_set_trace.exists()
            result.opened = open_tripwire.exists()
            result.read_credentials = credential_tripwire.exists()
            return result, calls

    def test_invalid_options_are_rejected_without_swift(self):
        for arguments in (("--jobs", "12"), ("--help",), ("--bump", "invalid")):
            with self.subTest(arguments=arguments):
                result, calls = self.run_script(*arguments, lint_status=77)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertFalse(calls)

    def test_invalid_job_count_is_rejected_before_lint(self):
        for build_jobs in ("0", "00", "-1", "1.5", "1 2", "seven"):
            with self.subTest(build_jobs=build_jobs):
                result, calls = self.run_script(build_jobs=build_jobs, lint_status=77)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn("MYCODER_BUILD_JOBS", result.stderr)
                self.assertFalse(calls)

    def test_empty_and_decimal_job_values_preserve_the_selected_profile(self):
        for build_jobs, expected in (("", "16"), ("002", "002")):
            with self.subTest(build_jobs=build_jobs):
                result, calls = self.run_script(build_jobs=build_jobs)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(len(calls), 2)
                self.assertEqual(calls[0], self.expected_lint(build_jobs))
                build = calls[1]
                self.assertEqual(build[build.index("--jobs") + 1], expected)
                self.assertIn("-Onone", build)

    def test_wrong_platform_and_missing_toolchain_never_start_lint(self):
        for options in ({"platform": "Linux"}, {"missing_tool": True}):
            with self.subTest(options=options):
                result, calls = self.run_script("--no-bump", **options)
                self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
                self.assertFalse(calls)

    def expected_lint(self, build_jobs="7"):
        command = ["run"]
        if build_jobs:
            command.extend(["--jobs", build_jobs])
        return command + ["--disable-sandbox", "mycoder-lint"]

    def expected_build(self, triple="x86_64-apple-macosx", opt="-Onone", scratch=None):
        command = [
            "build", "-c", "release", "--product", "myCoder", "--triple", triple,
            "--jobs", "7", "-Xswiftc", "-no-whole-module-optimization", "-Xswiftc", opt,
            "-Xswiftc", "-disable-batch-mode", "-Xswiftc", "-num-threads", "-Xswiftc", "0",
        ]
        if scratch is not None:
            command.extend(["--scratch-path", str(scratch)])
        return command

    def test_default_and_parallel_keep_lint_once_and_use_configured_jobs(self):
        for flags, opt in (((), "-Onone"), (("--parallel",), "-O")):
            with self.subTest(flags=flags):
                result, calls = self.run_script("--no-bump", *flags)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)  # Mock release failure.
                self.assertIn("No version bump", result.stdout)
                self.assertIn("BUILD FAILED for x86_64-apple-macosx", result.stdout)
                self.assertEqual(calls, [
                    self.expected_lint(),
                    self.expected_build(opt=opt),
                ])

    def test_explicit_eight_caps_lint_and_release(self):
        result, calls = self.run_script("--no-bump", "--parallel", build_jobs="8")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0], self.expected_lint("8"))
        self.assertEqual(calls[1][calls[1].index("--jobs") + 1], "8")
        self.assertIn("-O", calls[1])
        self.assertNotIn("-incremental", calls[1])
        self.assertIn("-disable-batch-mode", calls[1])
        self.assertEqual(calls[1][calls[1].index("-num-threads") + 1:], ["-Xswiftc", "0"])
        self.assertFalse(result.opened)
        self.assertFalse(result.read_credentials)

    def test_incremental_rejects_other_release_profiles_before_lint(self):
        for args in (("--incremental", "--parallel"), ("--universal", "--incremental")):
            with self.subTest(args=args):
                result, calls = self.run_script(*args, lint_status=77)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn("--incremental cannot be combined", result.stdout + result.stderr)
                self.assertFalse(calls)

    def test_incremental_packages_and_signs_only_its_own_artifacts(self):
        result, calls = self.run_script("--incremental", "--no-bump", build_status=0)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        scratch = result.fixture_root / ".build" / "incremental-release-x86_64"
        self.assertEqual(calls, [
            self.expected_lint(),
            self.expected_build(scratch=scratch),
        ])
        self.assertEqual(result.bundle, {
            "MacOS/myCoder": "incremental:x86_64-apple-macosx\n",
            "Info.plist": "fixture plist",
            "Resources/AppIcon.icns": "fixture icon",
            "Resources/Fixture.bundle/probe.txt": "incremental:asset\n",
            "Resources/mycoder-ssh-rollback.sh":
                (DRIVER.parent / "scripts/mycoder-ssh-rollback.sh").read_text(),
        })
        self.assertFalse(result.stale_bundle_leaked)
        self.assertIn("Signature verified", result.stdout)
        self.assert_packaged_without_launching(result)

    def test_incremental_failure_never_packages_a_standard_binary(self):
        result, calls = self.run_script("--incremental", build_status=91)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("BUILD FAILED for x86_64-apple-macosx", result.stdout)
        scratch = result.fixture_root / ".build" / "incremental-release-x86_64"
        self.assertEqual(calls, [
            self.expected_lint(),
            self.expected_build(scratch=scratch),
        ])
        self.assertFalse(result.bundle)
        self.assertFalse(result.sign_calls)
        self.assertFalse(result.opened)

    def assert_packaged_without_launching(self, result):
        self.assertEqual(result.bundle["Resources/mycoder-ssh-rollback.sh"],
                         (DRIVER.parent / "scripts/mycoder-ssh-rollback.sh").read_text())
        self.assertEqual(len(result.sign_calls), 2)
        sign, verify = result.sign_calls
        self.assertEqual(sign[:-1], ["--force", "--deep", "--sign", "Fixture identity"])
        self.assertEqual(verify[:-1], ["--verify", "--deep", "--strict"])
        self.assertEqual(sign[-1], verify[-1])
        staged = Path(sign[-1])
        self.assertEqual(staged.name, "myCoder.app")
        self.assertTrue(staged.parent.name.startswith(".mycoder-package."))
        self.assertFalse(result.opened)
        self.assertFalse(result.read_credentials)

    def test_standard_x86_and_universal_still_package_the_original_profile(self):
        for flags, bin_text in (
            ((), "standard:x86_64-apple-macosx\n"),
            (("--universal",), "standard:x86_64-apple-macosx\nstandard:arm64-apple-macosx\n"),
        ):
            with self.subTest(flags=flags):
                result, calls = self.run_script("--no-bump", *flags, build_status=0)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(result.bundle["MacOS/myCoder"], bin_text)
                self.assertEqual(result.bundle["Resources/Fixture.bundle/probe.txt"], "standard:asset\n")
                triples = ["x86_64-apple-macosx"]
                if flags:
                    triples.append("arm64-apple-macosx")
                self.assertEqual(calls, [
                    self.expected_lint(),
                    *(self.expected_build(triple) for triple in triples),
                ])
                self.assert_packaged_without_launching(result)

    def test_architecture_failure_preserves_existing_app_and_version(self):
        for flags, archs in (
            ((), "x86_64"), (("--incremental",), "x86_64"), (("--universal",), "x86_64 arm64"),
        ):
            for probe in ((archs, 2), ("", 0), ("arm64", 0), (archs + " x86_64", 0)):
                with self.subTest(flags=flags, probe=probe):
                    result, _ = self.run_script(
                        *flags, "--bump", "patch", build_status=0,
                        arch_probe=probe, prior_bundle=True,
                    )
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    expected = "Could not read architectures" if probe[1] else "Expected binary architectures"
                    self.assertIn(expected, result.stderr)
                    self.assertNotIn("Built v", result.stdout)
                    self.assertEqual(result.bundle, {"keep.txt": "previous build"})
                    self.assertFalse(result.version_written)
                    self.assertFalse(result.sign_calls)

    def test_universal_accepts_either_architecture_order(self):
        result, _ = self.run_script(
            "--universal", "--no-bump", build_status=0, arch_probe=("arm64 x86_64", 0),
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("archs: arm64 x86_64", result.stdout)
        self.assert_packaged_without_launching(result)

    def test_lint_failure_still_prevents_release(self):
        result, calls = self.run_script("--no-bump", lint_status=77)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Coding-standards lint failed", result.stdout)
        self.assertEqual(calls, [self.expected_lint()])


if __name__ == "__main__":
    unittest.main()
