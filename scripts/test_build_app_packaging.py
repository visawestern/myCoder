"""Test build-app.sh packaging inside temporary, fictional app fixtures."""
from pathlib import Path
import os
import plistlib
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

from publish_app_bundle import publish_app


HERE = Path(__file__).resolve().parent


class BuildPackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mycoder-package-test.")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.stubs = self.root / "stubs"
        self.stubs.mkdir()
        scripts = self.root / "scripts"
        scripts.mkdir()
        for name in ("bundle_digest.py", "publish_app_bundle.py", "mycoder-ssh-rollback.sh"):
            shutil.copy2(HERE / name, scripts / name)
        self.stub("PlistBuddy", """python3 - "$@" <<'PY'
import plistlib, sys
action, key, *values = sys.argv[2].split()
with open(sys.argv[3], 'rb') as f:
    plist = plistlib.load(f)
if action == 'Print':
    print(plist[key[1:]])
else:
    plist[key[1:]] = values[0]
    with open(sys.argv[3], 'wb') as f:
        plistlib.dump(plist, f)
PY
""")
        entry = (HERE.parent / "build-app.sh").read_text()
        # Replace only the hard-coded macOS CLI path in the fixture, not in
        # production. Everything from argument parsing to publish runs.
        (self.root / "build-app.sh").write_text(
            entry.replace("/usr/libexec/PlistBuddy", str(self.stubs / "PlistBuddy"))
        )
        self.stub("uname", "echo Darwin")
        self.stub("xcodebuild", "exit 0")
        self.stub("security", "exit 0")
        self.stub("stat", "echo 4096")
        self.stub("swift", """if [ "$1" = build ]; then
scratch=.build
while [ "$#" -gt 0 ]; do
    case "$1" in
      --triple) triple="$2"; shift ;;
      --scratch-path) scratch="$2"; shift ;;
    esac
    shift
done
mkdir -p "$scratch/$triple/release" .build/release
printf 'new-binary\n' > "$scratch/$triple/release/myCoder"
fi
""")
        self.stub("lipo", """case "$1" in
-archs) echo "${FAKE_ARCHS:-x86_64}" ;;
-create) /bin/cp "$2" "$5" ;;
esac
""")
        self.stub("cp", """if [ "$1" = -R ] && [ "$FAIL_RESOURCES" = 1 ]; then
    exit 41
fi
exec /bin/cp "$@"
""")
        self.stub("codesign", """for bundle do :; done
printf '%s\n' "$1" >> sign-calls
if [ "$1" = --force ]; then
    [ -f "$bundle/Contents/Resources/Fixture.bundle/asset" ] || exit 44
    [ -x "$bundle/Contents/Resources/mycoder-ssh-rollback.sh" ] || exit 45
    # Successful signing must see the old live package untouched.
    cat myCoder.app/Contents/MacOS/myCoder >> live-at-signing
    [ "$SIGN_RESULT" = 0 ] || exit "$SIGN_RESULT"
    printf 'fixture-signature\n' > "$bundle/signed-marker"
else
    [ -f "$bundle/signed-marker" ] || exit 46
    exit "$VERIFY_RESULT"
fi
""")
        self.source = self.root / "myCoder/Resources/Info.plist"
        self.source.parent.mkdir(parents=True)
        self.initial_version = {"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42"}
        self.source.write_bytes(plistlib.dumps(self.initial_version))
        self.app = self.root / "myCoder.app"
        self.binary = self.app / "Contents/MacOS/myCoder"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_text("old-binary\n")
        self.binary.chmod(0o755)
        (self.app / "Contents/Info.plist").write_bytes(self.source.read_bytes())
        self.release = self.root / ".build/x86_64-apple-macosx/release"
        asset = self.release / "Fixture.bundle/asset"
        asset.parent.mkdir(parents=True)
        asset.write_text("fixture resource")
        self.stamp = self.release / "myCoder.app.sha256"
        self.stamp.write_text("fixture previous receipt\n")

    def stub(self, name, body):
        file = self.stubs / name
        file.write_text("#!/bin/sh\n" + body + "\n")
        file.chmod(0o700)

    def build_environment(self, **overrides):
        env = dict(HOME=str(self.root), PATH=str(self.stubs) + os.pathsep + os.environ["PATH"],
                   CODESIGN_IDENTITY="Fake Build Test", FAIL_RESOURCES="0",
                   SIGN_RESULT="0", VERIFY_RESULT="0")
        env.update(overrides)
        return env

    def run_build(self, *flags, **overrides):
        return subprocess.run(["bash", "build-app.sh", *flags], cwd=self.root,
                              env=self.build_environment(**overrides), text=True,
                              capture_output=True, timeout=20)

    def terminate_parent_at_publish(self, pause_at):
        # The fixture pauses an OS operation without changing either production entry point.
        # Only this synthetic build shell receives TERM; the child must be coordinated by it.
        (self.stubs / "sitecustomize.py").write_text("""
import os
from pathlib import Path
import shutil
import time

root = Path(os.environ["HOME"])
point = os.environ["FIXTURE_PAUSE"]
replace, rmtree = os.replace, shutil.rmtree

def pause():
    ready = root / "publisher-ready"
    if ready.exists():
        return
    ready.touch()
    deadline = time.monotonic() + 10
    while not (root / "publisher-continue").exists() and time.monotonic() < deadline:
        time.sleep(0.01)

def replace_fixture(source, target):
    replace(source, target)
    if point == "incomplete" and Path(source).name == "next" and Path(target).name == "Info.plist":
        pause()

def rmtree_fixture(path, *args, **kwargs):
    if point == "committed" and Path(path).name.startswith(".mycoder-publish."):
        pause()
    return rmtree(path, *args, **kwargs)

os.replace, shutil.rmtree = replace_fixture, rmtree_fixture
""")
        env = self.build_environment(PYTHONPATH=str(self.stubs), FIXTURE_PAUSE=pause_at)
        command = ["bash", "build-app.sh", "--bump"]
        with subprocess.Popen(command, cwd=self.root, env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            deadline = time.monotonic() + 10
            ready = self.root / "publisher-ready"
            go = self.root / "publisher-continue"
            try:
                while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(ready.exists(), "publisher did not reach the requested fixture operation")
                process.send_signal(signal.SIGTERM)
                if pause_at == "committed":
                    go.touch()
                try:
                    stdout, stderr = process.communicate(timeout=3)
                except subprocess.TimeoutExpired:
                    # The pre-fix shell never forwards TERM. Release the
                    # blocked fixture so its wrong final state is observable.
                    go.touch()
                    stdout, stderr = process.communicate(timeout=10)
            finally:
                go.touch()
            return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)

    def assert_preserved(self, result, error=None):
        self.assertNotEqual(result.returncode, 0)
        log = result.stdout + result.stderr
        if error:
            self.assertIn(error, log)
        self.assertNotIn("✅ Built", log)
        self.assertNotIn("Version set:", log)
        self.assertEqual(self.binary.read_text(), "old-binary\n")
        self.assertEqual(self.source.read_bytes(), plistlib.dumps(self.initial_version))
        self.assertEqual((self.app / "Contents/Info.plist").read_bytes(), self.source.read_bytes())
        self.assertEqual(self.stamp.read_text(), "fixture previous receipt\n")
        self.assertFalse(list(self.root.glob(".mycoder-package.*")))

    def test_resource_copy_failure_preserves_app_version_and_stamp(self):
        self.assert_preserved(self.run_build("--bump", FAIL_RESOURCES="1"))
        self.assertFalse((self.root / "sign-calls").exists())

    def test_failed_signing_preserves_app_version_and_stamp(self):
        self.assert_preserved(self.run_build("--bump", SIGN_RESULT="31"), "Signing failed")
        self.assertEqual((self.root / "sign-calls").read_text(), "--force\n")

    def test_failed_signature_verification_preserves_app_version_and_stamp(self):
        self.assert_preserved(self.run_build("--bump", VERIFY_RESULT="32"),
                              "Signature verification failed")
        self.assertEqual((self.root / "sign-calls").read_text(), "--force\n--verify\n")
        self.assertEqual((self.root / "live-at-signing").read_text(), "old-binary\n")

    def test_signed_release_is_published_with_one_bump_and_warm_build_skips_signing(self):
        result = self.run_build("--bump")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("✅ Built v1.2.4 (build 43)", result.stdout)
        self.assertEqual(self.binary.read_text(), "new-binary\n")
        self.assertEqual((self.app / "signed-marker").read_text(), "fixture-signature\n")
        self.assertEqual((self.app / "Contents/Resources/Fixture.bundle/asset").read_text(),
                         "fixture resource")
        self.assertEqual((self.app / "Contents/Resources/mycoder-ssh-rollback.sh").read_bytes(),
                         (self.root / "scripts/mycoder-ssh-rollback.sh").read_bytes())
        self.assertEqual(plistlib.loads(self.source.read_bytes()),
                         {"CFBundleShortVersionString": "1.2.4", "CFBundleVersion": "43"})
        self.assertEqual((self.app / "Contents/Info.plist").read_bytes(), self.source.read_bytes())
        self.assertRegex(self.stamp.read_text(), r"^[a-f0-9]{64} [a-f0-9]{64}\n$")
        warm = self.run_build()
        self.assertEqual(warm.returncode, 0, warm.stdout + warm.stderr)
        self.assertIn("App unchanged, keeping myCoder.app", warm.stdout)
        self.assertEqual((self.root / "sign-calls").read_text(), "--force\n--verify\n")
        self.assertFalse(list(self.root.glob(".mycoder-package.*")))
        self.assertEqual((self.root / "live-at-signing").read_text(), "old-binary\n")

    def test_parent_term_during_publication_rolls_back_app_and_metadata(self):
        result = self.terminate_parent_at_publish("incomplete")
        self.assertEqual(result.returncode, 143, result.stdout + result.stderr)
        self.assert_preserved(result)
        self.assertIn("publication interrupted by signal", result.stderr)

    def test_parent_term_after_publication_reports_committed_success(self):
        result = self.terminate_parent_at_publish("committed")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("✅ Built v1.2.4 (build 43)", result.stdout)
        self.assertEqual(self.binary.read_text(), "new-binary\n")
        self.assertEqual(plistlib.loads(self.source.read_bytes()),
                         {"CFBundleShortVersionString": "1.2.4", "CFBundleVersion": "43"})
        self.assertEqual((self.app / "Contents/Info.plist").read_bytes(), self.source.read_bytes())
        self.assertRegex(self.stamp.read_text(), r"^[a-f0-9]{64} [a-f0-9]{64}\n$")
        self.assertFalse(list(self.root.glob(".mycoder-package.*")))

    def test_no_identity_still_publishes_unsigned_build(self):
        result = self.run_build(CODESIGN_IDENTITY="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("No code-signing identity found", result.stdout)
        self.assertEqual(self.binary.read_text(), "new-binary\n")
        self.assertFalse((self.root / "sign-calls").exists())
        self.assertEqual(self.source.read_bytes(), plistlib.dumps(self.initial_version))

    def test_verify_build_does_not_replace_regular_app(self):
        result = self.run_build(MYCODER_VERIFY_BUILD="1", CODESIGN_IDENTITY="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.binary.read_text(), "old-binary\n")
        self.assertEqual((self.root / ".build/myCoder-verify.app/Contents/MacOS/myCoder").read_text(),
                         "new-binary\n")
        self.assertRegex((self.release / "myCoder-verify.app.sha256").read_text(),
                         r"^[a-f0-9]{64} [a-f0-9]{64}\n$")
        self.assertEqual(self.stamp.read_text(), "fixture previous receipt\n")

    def test_publish_error_after_version_switch_restores_old_app_metadata(self):
        stage = self.root / "stage"
        staged = stage / "myCoder.app"
        staged.mkdir(parents=True)
        (staged / "new").write_text("new")
        next_version, next_stamp = stage / "plist", stage / "stamp"
        next_version.write_text("new-version")
        next_stamp.write_text("new-stamp")
        real_replace = os.replace

        def fail_receipt(source, destination):
            if destination == self.stamp and source.name == "next":
                raise OSError("fixture commit error")
            real_replace(source, destination)

        with patch("publish_app_bundle.os.replace", side_effect=fail_receipt):
            with self.assertRaisesRegex(OSError, "fixture commit error"):
                publish_app(staged, self.app, next_stamp, self.stamp, (next_version, self.source))
        self.assertEqual(self.binary.read_text(), "old-binary\n")
        self.assertEqual(self.source.read_bytes(), plistlib.dumps(self.initial_version))
        self.assertEqual(self.stamp.read_text(), "fixture previous receipt\n")
        self.assertTrue((staged / "new").is_file())
        self.assertFalse((stage / "previous.app").exists())


if __name__ == "__main__":
    unittest.main()
