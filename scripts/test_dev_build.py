"""Check that local build wrappers preserve SwiftPM's cache and option boundaries."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class DevBuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name, "project with spaces")
        scripts = self.root / "scripts"
        scripts.mkdir(parents=True)
        for name in ("build-dev.sh", "test-module.sh", "finish_test_defaults.py"):
            shutil.copy2(Path(__file__).with_name(name), scripts / name)
        binaries = self.root / "bin"
        binaries.mkdir()
        tool = binaries / "swift"
        tool.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "if 'RECORD_TEST_TMP' in os.environ:\n"
            "    tmp = os.environ['TMPDIR']\n"
            "    assert os.path.samefile(tmp, os.environ['MYCODER_TEST_TMP'])\n"
            "    assert os.path.isdir(tmp) and not os.listdir(tmp)\n"
            "    open(os.environ['RECORD_TEST_TMP'], 'a').write(tmp + '\\n')\n"
            "    open(os.path.join(tmp, 'mycoder-test-global.db'), 'w').close()\n"
            "    sys.exit(int(os.getenv('TEST_EXIT_CODE', '0')))\n"
            "print(json.dumps([os.getcwd(), os.getenv('MYCODER_SCOPED_TEST_TARGET'), sys.argv[1:]]))\n"
        )
        tool.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{binaries}:{os.environ['PATH']}")
        self.env.pop("MYCODER_DISABLE_SPM_SANDBOX", None)
        self.env.pop("MYCODER_SCOPED_TEST_TARGET", None)

    def invoke(self, name, *args, env=None):
        return subprocess.run(
            [str(self.root / "scripts" / name), *args], cwd="/",
            env=dict(self.env, **(env or {})), capture_output=True, text=True, check=False,
        )

    def assert_command(self, result, scope, arguments):
        self.assertEqual(result.returncode, 0, result.stderr)
        cwd, actual_scope, actual_arguments = json.loads(result.stdout)
        self.assertEqual(Path(cwd).resolve(), self.root.resolve())
        self.assertEqual(actual_scope, scope)
        self.assertEqual(actual_arguments, arguments)

    def test_dev_defaults_to_app_in_private_cache_without_scope(self):
        result = self.invoke("build-dev.sh", env={"MYCODER_SCOPED_TEST_TARGET": "MyCoderCoreTests"})
        self.assert_command(result, None, ["build", "--product", "myCoder", "--scratch-path", ".build/dev-app"])

    def test_explicit_target_and_other_swiftpm_flags_are_forwarded(self):
        result = self.invoke("build-dev.sh", "--target", "MyCoderUI", "--jobs", "1", "--verbose")
        self.assert_command(result, None, [
            "build", "--target", "MyCoderUI", "--scratch-path", ".build/dev-targets/MyCoderUI",
            "--jobs", "1", "--verbose",
        ])

    def test_sandbox_opt_out_is_explicit(self):
        result = self.invoke("build-dev.sh", env={"MYCODER_DISABLE_SPM_SANDBOX": "1"})
        self.assert_command(result, None, [
            "build", "--product", "myCoder", "--scratch-path", ".build/dev-app", "--disable-sandbox",
        ])

    def test_scope_uses_stable_target_private_scratch_and_keeps_filter(self):
        result = self.invoke("test-module.sh", "MyCoderCoreTests", "--filter", "one pattern")
        self.assert_command(result, "MyCoderCoreTests", [
            "test", "--scratch-path", ".build/module-tests/MyCoderCoreTests", "--filter", "one pattern",
        ])

    def test_scoped_runs_have_clean_databases_even_after_failure(self):
        paths = self.root / "temporary-directories"
        for code in (1, 0):
            result = self.invoke("test-module.sh", "MyCoderStorageTests", env={
                "TMPDIR": str(self.root), "RECORD_TEST_TMP": str(paths), "TEST_EXIT_CODE": str(code),
            })
            self.assertEqual(result.returncode, code, result.stderr)
        first, second = paths.read_text().splitlines()
        self.assertNotEqual(first, second)
        self.assertFalse(Path(first).exists())
        self.assertFalse(Path(second).exists())

    def test_scoped_runner_keeps_primary_failure_and_reports_cleanup_only_failure(self):
        # A fake Swift command and failure injector isolate exit propagation;
        # the ordinary wrapper tests above use the actual cleanup helper.
        cleanup = self.root / "scripts" / "finish_test_defaults.py"
        cleanup.write_text(
            "from pathlib import Path\n"
            "import sys\n"
            "assert (Path(sys.argv[1]) / 'mycoder-test-global.db').is_file()\n"
            "sys.exit('fixture cleanup failure')\n",
            encoding="utf-8",
        )
        paths = self.root / "cleanup-failure-directories"
        for swift_code, expected in ((7, 7), (0, 1)):
            with self.subTest(swift_code=swift_code):
                result = self.invoke("test-module.sh", "MyCoderStorageTests", env={
                    "TMPDIR": str(self.root), "RECORD_TEST_TMP": str(paths),
                    "TEST_EXIT_CODE": str(swift_code),
                })
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertIn("fixture cleanup failure", result.stderr)
        self.assertEqual(len(paths.read_text().splitlines()), 2)
        self.assertTrue(all(not Path(path).exists() for path in paths.read_text().splitlines()))

    def test_scope_rejects_conflicting_or_stale_options_before_running_swift(self):
        for args in (
            ("myCoderManualTests",),
            ("../../outside",),
            ("MyCoderCoreTests", "--skip-build"),
            ("MyCoderCoreTests", "--scratch-path=.build"),
            ("MyCoderCoreTests", "--package-path", "/"),
            ("MyCoderCoreTests", "--package-path=/"),
            ("MyCoderCoreTests", "-C/"),
        ):
            with self.subTest(args=args):
                result = self.invoke("test-module.sh", *args)
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertFalse(result.stdout)

    def test_dev_rejects_an_override_of_the_selected_graph_or_scratch(self):
        for args in (
            ("--target", "../../outside"),
            ("--target", "MyCoderUI", "--product=myCoder"),
            ("--jobs", "1", "--scratch-path", ".build"),
            ("--package-path=/",),
            ("--build-tests",),
        ):
            with self.subTest(args=args):
                result = self.invoke("build-dev.sh", *args)
                self.assertEqual(result.returncode, 2)
                self.assertFalse(result.stdout)

    def test_missing_target_fails_without_calling_swift(self):
        result = self.invoke("build-dev.sh", "--target")
        self.assertEqual(result.returncode, 2)
        self.assertFalse(result.stdout)


if __name__ == "__main__":
    unittest.main()
