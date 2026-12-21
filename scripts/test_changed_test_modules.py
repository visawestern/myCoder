"""Exercise test selection on a real temporary git history with a SwiftPM recorder."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class ModuleSelectionTests(unittest.TestCase):
    core = "myCoder/Sources/Core/a.swift"
    logic = "myCoder/Sources/ServicesLayer/b.swift"
    suite = "myCoder/ServicesTests/SampleTests.swift"

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name, "work tree")
        scripts = self.root / "scripts"
        scripts.mkdir(parents=True)
        for name in ("run-tests-only.sh", "test-module.sh", "changed_test_modules.py", "finish_test_defaults.py"):
            shutil.copy2(Path(__file__).with_name(name), scripts / name)
        recorder = self.root / "swift"
        recorder.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "print(json.dumps([os.getenv('MYCODER_SCOPED_TEST_TARGET'), sys.argv[1:]]))\n"
            "sys.exit(19 if os.getenv('FAIL_TARGET') == os.getenv('MYCODER_SCOPED_TEST_TARGET', 'none') else 0)\n"
        )
        recorder.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}")
        self.env.pop("FAIL_TARGET", None)
        self.git("init", "-q")
        self.write(".gitignore", ".build/\n")
        self.write("Package.swift")
        for path in [self.core, self.logic, self.suite]:
            self.write(path)
        self.commit()

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True)

    def commit(self):
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
                 "commit", "-qm", "fixture")

    def write(self, path, text="initial"):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def invoke(self, *args, fail=None, expected=0):
        env = dict(self.env)
        if fail:
            env["FAIL_TARGET"] = fail
        result = subprocess.run([str(self.root / "scripts/run-tests-only.sh"), *args],
                                cwd="/", env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, expected, result.stderr)
        return [json.loads(s) for s in result.stdout.splitlines() if s.startswith("[")]

    def targets(self, *args, **kwargs):
        return [m for m, flags in self.invoke(*args, **kwargs)]

    def test_staged_unstaged_untracked_and_delete(self):
        self.write(self.core, "staged")
        self.git("add", self.core)
        self.write(self.logic, "unstaged")
        self.write("myCoder/ServicesTests/with space.swift")
        self.write("myCoder/LintTests/SomeTests.swift")
        self.assertEqual(self.targets(), ["MyCoderCoreTests", "MyCoderServicesTests", "MyCoderLintTests"])
        self.assertEqual(self.targets(), [])
        self.commit()
        self.assertEqual(self.targets(), [])
        (self.root / self.logic).unlink()
        self.assertEqual(self.targets(), ["MyCoderServicesTests"])
        self.write(self.logic, "unstaged")
        self.assertEqual(self.targets(), ["MyCoderServicesTests"])

    def test_initial_clean_tree_uses_last_commit_and_tracks_later_commits(self):
        self.write(self.core, "new")
        self.commit()
        self.assertEqual(self.targets(), ["MyCoderCoreTests"])
        self.write("myCoder/Sources/UILayer/App.swift")
        self.commit()
        self.assertEqual(self.targets(), ["myCoderTests"])
        self.assertEqual(self.targets("--since", "HEAD~2"), ["MyCoderCoreTests", "myCoderTests"])
        self.assertEqual(self.targets(), [])

    def test_move_across_modules_and_shared_helpers(self):
        (self.root / self.logic).rename(self.root / "myCoder/Sources/Core/b.swift")
        self.git("add", ".")
        self.assertEqual(self.targets(), ["MyCoderCoreTests", "MyCoderServicesTests"])
        self.write("myCoder/TestSupport/Storage/DB.swift")
        self.assertEqual(self.targets(), ["MyCoderStorageTests", "MyCoderServicesTests", "myCoderTests"])
        self.write("myCoder/TestSupport/Common/Shared.swift")
        common = self.targets()
        self.assertEqual(len(common), 6)
        self.assertNotIn("MyCoderLintTests", common)

    def test_changed_script_manual_or_docs_only_needs_no_build(self):
        self.write("scripts/local.py")
        self.write("README.md")
        self.write("myCoder/ManualTests/LiveTests.swift")
        self.assertEqual(self.targets(), [])
        self.write("Package.swift", "updated")
        targets = self.targets()
        self.assertEqual(len(targets), 7)
        self.assertNotIn("myCoderManualTests", targets)

    def test_filter_preserved_and_does_not_consume_pending_work(self):
        self.write(self.core, "changed")
        calls = self.invoke("--filter", "SampleTests")
        self.assertEqual([m for m, _ in calls], ["MyCoderServicesTests"])
        self.assertEqual(calls[0][1][-2:], ["--filter", "SampleTests"])
        self.assertEqual(self.targets("--plan"), [])
        self.assertEqual(self.targets(), ["MyCoderCoreTests"])
        full = self.invoke("--filter", "SampleTests|OtherTests")
        self.assertIsNone(full[0][0])
        self.assertEqual(full[0][1].count("--filter"), 1)
        self.assertIn("--skip", full[0][1])

    def test_filter_with_multiple_known_suites_builds_only_the_owners(self):
        self.write("myCoder/CoreTests/OtherTests.swift")
        pattern = "SampleTests|OtherTests/testA"
        calls = self.invoke("--filter", pattern)
        self.assertEqual([target for target, _ in calls], ["MyCoderCoreTests", "MyCoderServicesTests"])
        self.assertTrue(all(args[-2:] == ["--filter", pattern] for _, args in calls))
        self.assertEqual(self.targets(), ["MyCoderCoreTests"])

    def test_successful_modules_are_not_repeated_after_partial_failure(self):
        self.write(self.core, "changed")
        self.write(self.suite, "changed")
        self.assertEqual(self.targets(fail="MyCoderServicesTests", expected=19),
                         ["MyCoderCoreTests", "MyCoderServicesTests"])
        self.assertEqual(self.targets(), ["MyCoderServicesTests"])
        self.assertEqual(self.targets(), [])

    def test_explicit_selection_rejects_wrong_module_or_revision(self):
        self.assertEqual(self.targets("--module", "MyCoderCoreTests,MyCoderCoreTests"), ["MyCoderCoreTests"])
        self.assertEqual(self.targets("--module", "myCoderManualTests", expected=2), [])
        self.assertEqual(self.targets("--all"), [None])
        self.assertEqual(self.targets("--since", "invalid-SHA", expected=128), [])


if __name__ == "__main__":
    unittest.main()
