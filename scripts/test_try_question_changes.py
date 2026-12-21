#!/usr/bin/env python3
import subprocess
import tempfile
import unittest
from pathlib import Path

from try_question_changes import changed_production_lines


class TryQuestionChangesTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="try-question-changes-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.git("init", "-q")
        self.path = "myCoder/Sources/Foo/old name.swift"
        self.write(self.path, "let kept = try? old()\nlet replaced = try? oldToo()\nlet unchanged = 1\n")
        self.base = self.commit("base")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True)

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def commit(self, message):
        self.git("add", "-A")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", message)
        return self.git("rev-parse", "HEAD").strip()

    def test_replacing_one_old_optional_try_reports_only_the_changed_line(self):
        self.write(self.path, "let kept = try? old()\nlet replaced = try? new()\nlet unchanged = 1\n")
        self.write("myCoder/Tests/Test.swift", "let unrelated = try? fixture()\n")
        self.commit("swap while count is unchanged")
        self.assertEqual(changed_production_lines(self.root, self.base), {self.path: [2]})

    def test_insertion_preserves_old_line_and_plain_rename_has_no_additions(self):
        self.write(self.path, "// prefix\nlet kept = try? old()\nlet replaced = try? oldToo()\nlet unchanged = 1\n")
        changed = self.commit("insert one comment")
        self.assertEqual(changed_production_lines(self.root, self.base), {self.path: [1]})
        self.git("mv", self.path, "myCoder/Sources/Foo/новое имя.swift")
        self.commit("rename without content changes")
        self.assertEqual(changed_production_lines(self.root, changed), {})

    def test_missing_base_fails_instead_of_disabling_the_guard(self):
        with self.assertRaises(ValueError):
            changed_production_lines(self.root, "not-a-sha")
        with self.assertRaises(subprocess.CalledProcessError):
            changed_production_lines(self.root, "f" * 40)


if __name__ == "__main__":
    unittest.main()
