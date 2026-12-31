"""Exercise release packaging in a temporary project, without building or signing the app."""

import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

if __package__:
    from .bundle_digest import bundle_digest
else:
    from bundle_digest import bundle_digest


class DigestTests(unittest.TestCase):
    def test_contents_paths_permissions_links_and_identity_but_not_timestamps(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory, "assets.bundle")
            bundle.mkdir()
            data = bundle / "sample"
            data.write_bytes(b"first")
            link = bundle / "link"
            link.symlink_to("sample")
            original = bundle_digest("A", [bundle])
            os.utime(data, (10, 10))
            self.assertEqual(bundle_digest("A", [bundle]), original)
            self.assertNotEqual(bundle_digest("B", [bundle]), original)
            data.write_bytes(b"other")
            self.assertNotEqual(bundle_digest("A", [bundle]), original)
            data.write_bytes(b"first")
            mode = data.stat().st_mode
            data.chmod(mode ^ 0o100)
            self.assertNotEqual(bundle_digest("A", [bundle]), original)
            data.chmod(mode)
            link.unlink()
            link.symlink_to("missing")
            self.assertNotEqual(bundle_digest("A", [bundle]), original)
            link.unlink()
            link.symlink_to("sample")
            self.assertEqual(bundle_digest("A", [bundle]), original)
            data.rename(bundle / "renamed")
            self.assertNotEqual(bundle_digest("A", [bundle]), original)


class ReleaseBuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name, "project with spaces")
        scripts = self.root / "scripts"
        scripts.mkdir(parents=True)
        source = Path(__file__).resolve().parent
        tools = self.root / "bin"
        tools.mkdir()
        plist_buddy = tools / "PlistBuddy"
        driver = (source.parent / "build-app.sh").read_text()
        # Keep macOS-only preflight deterministic without using the real system tools.
        (self.root / "build-app.sh").write_text(
            driver.replace("/usr/libexec/PlistBuddy", shlex.quote(str(plist_buddy)))
        )
        for helper in ("bundle_digest.py", "publish_app_bundle.py", "mycoder-ssh-rollback.sh"):
            shutil.copy2(source / helper, scripts)
        self.rollback_helper = scripts / "mycoder-ssh-rollback.sh"
        resources = self.root / "myCoder/Resources"
        resources.mkdir(parents=True)
        self.info = resources / "Info.plist"
        self.info.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="1.2.3", CFBundleVersion="8")))
        self.icon = resources / "AppIcon.icns"
        self.icon.write_text("icon")
        self.app = self.root / "myCoder.app/Contents"
        self.intel = self.root / ".build/x86_64-apple-macosx/release/myCoder"
        self.arm = self.root / ".build/arm64-apple-macosx/release/myCoder"
        for binary in (self.intel, self.arm):
            binary.parent.mkdir(parents=True)
        self.intel.write_text("x86")
        self.arm.write_text("arm")
        (self.root / ".build/release").symlink_to(self.intel.parent)
        self.asset = self.intel.parent / "My Data.bundle/ru.lproj/label"
        self.asset.parent.mkdir(parents=True)
        self.asset.write_text("text")

        self.open_tripwire = self.root / "open-tripwire"
        self.credential_tripwire = self.root / "credential-tripwire"
        self.cleanup_trace = self.root / "cleanup-trace"
        self.cleanup_sentinel = self.root / "cleanup-outside-sentinel"
        self.cleanup_sentinel.write_text("keep outside stage")
        self.env = dict(PATH=f"{tools}:/usr/bin:/bin", CODESIGN_IDENTITY="Test identity",
                        HOME=str(self.root), TMPDIR=str(self.root),
                        MYCODER_BUILD_JOBS="3", MYCODER_SCOPED_TEST_TARGET="MyCoderCoreTests",
                        MYCODER_INCREMENTAL_RELEASE="stale",
                        PYTHON=sys.executable, OPEN_TRIPWIRE=str(self.open_tripwire),
                        CREDENTIAL_TRIPWIRE=str(self.credential_tripwire),
                        CLEANUP_TRACE=str(self.cleanup_trace), CLEANUP_SENTINEL=str(self.cleanup_sentinel))
        self.stub(tools / "uname", 'test "$1" = -s && echo Darwin')
        self.stub(tools / "stat", 'test "$1" = -f && wc -c < "$3"')
        self.stub(plist_buddy, """
            exec "$PYTHON" -I -S -c '
import plistlib
from pathlib import Path
import sys

assert sys.argv[1] == "-c"
operation, key, *value = sys.argv[2].split()
path = Path(sys.argv[3])
data = plistlib.loads(path.read_bytes())
if operation == "Print" and not value:
    print(data[key[1:]])
elif operation == "Set" and len(value) == 1:
    data[key[1:]] = value[0]
    path.write_bytes(plistlib.dumps(data))
else:
    raise SystemExit("unexpected PlistBuddy arguments")
' "$@"
        """)
        self.stub(tools / "swift", """
            test -z "${MYCODER_SCOPED_TEST_TARGET:-}"
            echo "record swift $*"
            case "$1" in
                run)
                    test -z "${MYCODER_INCREMENTAL_RELEASE:-}"
                    exit 0 ;;
                build)
                    test "${MYCODER_INCREMENTAL_RELEASE:-}" = 1
                    exit "${BUILD_RESULT:-0}" ;;
                *) exit 77 ;;
            esac
        """)
        self.stub(tools / "codesign", """
            echo "record codesign $*"
            case "$1" in
                --force) exit "${SIGN_RESULT:-0}" ;;
                --verify) exit "${VERIFY_RESULT:-0}" ;;
                *) exit 77 ;;
            esac
        """)
        self.stub(tools / "lipo", """
            case "$1" in
                -create) test "${MERGE_RESULT:-0}" = 0 && cat "$2" "$3" > "$5" ;;
                -archs)
                    case "$(cat "$2")" in
                        x86arm|"x86new arm") echo "x86_64 arm64" ;;
                        x86|testing|"new executable") echo "x86_64" ;;
                        *) exit 79 ;;
                    esac
                    ;;
                *) exit 77 ;;
            esac
        """)
        self.stub(tools / "python3", """
            if [ "${FAIL_OUTPUT_HASH:-0}" = 1 ] && [ "${1##*/}" = bundle_digest.py ]; then
                case "${3:-}" in
                    */.mycoder-package.*/myCoder.app|.mycoder-package.*/myCoder.app|myCoder.app) exit 42 ;;
                esac
            fi
            exec "$PYTHON" -I -S "$@"
        """)
        self.stub(tools / "xcodebuild", "exit 77")
        self.stub(tools / "security", ': > "$CREDENTIAL_TRIPWIRE"; exit 77')
        self.stub(tools / "open", ': > "$OPEN_TRIPWIRE"; exit 94')
        # Simulate only rm's final private mktemp directory cleanup, after
        # removing its own children. The stage inode stays unchanged.
        self.stub(tools / "rm", """
            if [ -n "${CLEANUP_RACE:-}" ] && [ "${1:-}" = -rf ] && [ "${2:-}" = -- ]; then
                # mktemp preserves the leading ./ for ordinary myCoder.app;
                # verify-only uses .build/.mycoder-package.* instead.
                stage_path="${3:-}"
                case "${stage_path#./}" in
                    .mycoder-package.*|.build/.mycoder-package.*)
                        if [ ! -e "$CLEANUP_TRACE" ]; then
                            printf '%s\\n' "$3" > "$CLEANUP_TRACE"
                            shopt -s nullglob dotglob
                            for entry in "$3"/*; do /bin/rm -rf -- "$entry"; done
                            case "$CLEANUP_RACE" in
                                finder) printf 'Finder residue' > "$3/.DS_Store" ;;
                                symlink) ln -s "$CLEANUP_SENTINEL" "$3/.DS_Store" ;;
                                foreign)
                                    ln -s "$CLEANUP_SENTINEL" "$3/.DS_Store"
                                    printf 'unknown residue' > "$3/keep.txt"
                                    ;;
                                replaced)
                                    mv "$3" "$3.fixture-original"
                                    mkdir "$3"
                                    printf 'replacement not owned' > "$3/.DS_Store"
                                    ;;
                                *) exit 74 ;;
                            esac
                            echo 'fixture: Directory not empty' >&2
                            exit 73
                        fi
                        ;;
                esac
            fi
            exec /bin/rm "$@"
        """)
        self.stub(scripts / "run-tests-only.sh", 'echo "record test $*"')

    @staticmethod
    def stub(path, body):
        path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    def build(self, *args, failed=False, **env):
        result = subprocess.run(
            ["/bin/bash", str(self.root / "build-app.sh"), *args], cwd="/",
            # Keep a finite bound but allow slow synthetic packaging on a
            # busy compiler host; this does not delay a completed subprocess.
            env=dict(self.env, **env), capture_output=True, text=True, check=False, timeout=120,
        )
        self.last_build_result = result
        self.assertFalse(self.open_tripwire.exists(), "Offline packaging must never launch an app")
        self.assertFalse(self.credential_tripwire.exists(), "Explicit synthetic identity must not discover credentials")
        self.assertEqual(result.returncode != 0, failed, result.stdout + result.stderr)
        return result.stdout

    def test_warm_run_keeps_installed_app_but_checks_swiftpm_and_explicit_tests(self):
        first = self.build()
        self.assertNotIn("record test", first)
        self.assertIn("record codesign --force", first)
        binary = self.app / "MacOS/myCoder"
        os.utime(binary, (10, 10))
        self.intel.touch()
        second = self.build("--with-tests")
        self.assertIn("record test", second)
        self.assertIn("record swift build -c release --product myCoder", second)
        self.assertIn("--jobs 3", second)
        self.assertNotIn("-Xswiftc -incremental", second)
        self.assertIn("-Xswiftc -disable-batch-mode -Xswiftc -num-threads -Xswiftc 0", second)
        self.assertNotIn("record codesign --force", second)
        self.assertEqual(binary.stat().st_mtime, 10)

    def test_input_changes_and_output_tampering_force_repackaging(self):
        self.build()
        installed = self.app / "Resources/My Data.bundle/ru.lproj/label"
        self.asset.write_text("new")
        self.build()
        self.assertEqual(installed.read_text(), "new")
        installed.unlink()
        self.build()
        self.assertEqual(installed.read_text(), "new")
        self.icon.unlink()
        self.build()
        self.assertFalse((self.app / "Resources/AppIcon.icns").exists())
        self.intel.write_text("new executable")
        self.build()
        self.assertEqual((self.app / "MacOS/myCoder").read_text(), "new executable")
        self.assertIn("record codesign --force", self.build(CODESIGN_IDENTITY="Another identity"))

    def test_rollback_helper_copy_and_digest_invalidate_package(self):
        self.build()
        installed = self.app / "Resources/mycoder-ssh-rollback.sh"
        self.assertEqual(installed.read_bytes(), self.rollback_helper.read_bytes())
        # A private umask may remove group/other execute permission.
        self.assertTrue(os.access(installed, os.X_OK))
        self.assertNotIn("record codesign --force", self.build())
        # Change only the helper. The binary, plist and all other inputs stay.
        self.rollback_helper.write_bytes(self.rollback_helper.read_bytes() + b"\n# fixture change\n")
        self.assertIn("record codesign --force", self.build())
        self.assertEqual(installed.read_bytes(), self.rollback_helper.read_bytes())

    def test_verification_build_has_independent_destination_and_stamp(self):
        self.build()
        self.intel.write_text("testing")
        self.build(MYCODER_VERIFY_BUILD="1")
        self.assertEqual((self.root / ".build/myCoder-verify.app/Contents/MacOS/myCoder").read_text(), "testing")
        self.assertEqual((self.app / "MacOS/myCoder").read_text(), "x86")
        self.intel.write_text("x86")
        self.assertNotIn("record codesign --force", self.build())

    def test_universal_tracks_both_slices(self):
        self.build()
        self.build("--universal")
        binary = self.app / "MacOS/myCoder"
        self.assertEqual(binary.read_text(), "x86arm")
        self.assertNotIn("record codesign --force", self.build("--universal"))
        self.arm.write_text("new arm")
        self.build("--universal")
        self.assertEqual(binary.read_text(), "x86new arm")
        self.build()
        self.assertEqual(binary.read_text(), "x86")

    def test_bump_only_after_successful_build_and_merge(self):
        before = self.info.read_bytes()
        self.build("--bump", failed=True, BUILD_RESULT="1")
        self.assertEqual(self.info.read_bytes(), before)
        self.build("--universal", "--bump", failed=True, MERGE_RESULT="1")
        self.assertEqual(self.info.read_bytes(), before)
        self.build("--bump")
        self.assertEqual(plistlib.loads((self.app / "Info.plist").read_bytes()),
                         dict(CFBundleShortVersionString="1.2.4", CFBundleVersion="9"))
        self.assertNotIn("record codesign --force", self.build())

    def test_signing_failures_are_retried(self):
        self.build(failed=True, SIGN_RESULT="1")
        self.assertFalse(self.app.exists())
        self.assertIn("record codesign --force", self.build(failed=True, VERIFY_RESULT="1"))
        self.assertFalse(self.app.exists())
        self.assertIn("record codesign --force", self.build())

    def test_finder_cleanup_race_preserves_committed_verify_build_success(self):
        output = self.build(MYCODER_VERIFY_BUILD="1", CLEANUP_RACE="finder")
        self.assertTrue(self.cleanup_trace.exists(), "synthetic first rm did not race")
        self.assertIn("stage cleanup retried successfully", output)
        self.assertEqual(self.last_build_result.returncode, 0)
        bundle = self.root / ".build/myCoder-verify.app/Contents"
        self.assertEqual((bundle / "MacOS/myCoder").read_text(), "x86")
        self.assertTrue((self.intel.parent / "myCoder-verify.app.sha256").is_file())
        self.assertFalse(list((self.root / ".build").glob(".mycoder-package.*")))
        self.assertEqual(self.cleanup_sentinel.read_text(), "keep outside stage")
        self.assertFalse(self.app.exists())

    def test_finder_cleanup_race_preserves_original_packaging_failure(self):
        self.build(failed=True, SIGN_RESULT="42", CLEANUP_RACE="finder")
        self.assertTrue(self.cleanup_trace.exists())
        self.assertEqual(self.last_build_result.returncode, 1, "cleanup must not replace original exit with 73")
        self.assertFalse(self.app.exists())
        self.assertFalse((self.intel.parent / "myCoder.app.sha256").exists())
        self.assertFalse(list(self.root.glob(".mycoder-package.*")))

    def test_cleanup_retry_leaves_unexpected_residue_and_external_symlink_untouched(self):
        self.build(CLEANUP_RACE="foreign")
        self.assertTrue(self.cleanup_trace.exists())
        self.assertEqual(self.last_build_result.returncode, 0)
        self.assertIn("cleanup incomplete; preserved", self.last_build_result.stderr)
        stages = list(self.root.glob(".mycoder-package.*"))
        self.assertEqual(len(stages), 1)
        self.assertEqual((stages[0] / "keep.txt").read_text(), "unknown residue")
        self.assertTrue((stages[0] / ".DS_Store").is_symlink())
        self.assertEqual(self.cleanup_sentinel.read_text(), "keep outside stage")
        self.assertEqual((self.app / "MacOS/myCoder").read_text(), "x86")

    def test_cleanup_retry_refuses_a_symlink_even_when_it_is_the_only_residue(self):
        self.build(CLEANUP_RACE="symlink")
        self.assertTrue(self.cleanup_trace.exists())
        self.assertEqual(self.last_build_result.returncode, 0)
        self.assertIn("cleanup incomplete; preserved", self.last_build_result.stderr)
        stages = list(self.root.glob(".mycoder-package.*"))
        self.assertEqual(len(stages), 1)
        self.assertTrue((stages[0] / ".DS_Store").is_symlink())
        self.assertEqual(self.cleanup_sentinel.read_text(), "keep outside stage")

    def test_cleanup_retry_never_removes_a_replaced_stage_directory(self):
        self.build(CLEANUP_RACE="replaced")
        self.assertTrue(self.cleanup_trace.exists())
        self.assertEqual(self.last_build_result.returncode, 0)
        self.assertIn("cleanup incomplete; preserved", self.last_build_result.stderr)
        path = self.root / self.cleanup_trace.read_text().strip()
        self.assertEqual((path / ".DS_Store").read_text(), "replacement not owned")
        self.assertTrue(path.with_name(path.name + ".fixture-original").is_dir())
        self.assertEqual(self.cleanup_sentinel.read_text(), "keep outside stage")

    def test_failed_output_digest_cannot_publish_a_cache_hit(self):
        for _ in range(2):
            self.build(failed=True, FAIL_OUTPUT_HASH="1")
            self.assertFalse(self.app.exists())
            self.assertFalse((self.intel.parent / "myCoder.app.sha256").exists())
        self.assertIn("record codesign --force", self.build())


if __name__ == "__main__":
    unittest.main()
