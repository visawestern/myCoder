"""Проверка плана CI на локальной истории, без GitHub и SwiftPM."""

import subprocess
import tempfile
import unittest
from pathlib import Path

from ci_commits import matrix


class CommitMatrixTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q")
        self.base = self.commit("README.md", "base")
        self.code = self.commit("Example.swift", "let x = 1")
        self.docs = self.commit("README.md", "docs")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
             "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args],
            cwd=self.root, text=True
        ).strip()

    def commit(self, path, body):
        (self.root / path).write_text(body)
        self.git("add", path)
        self.git("commit", "-qm", body)
        return self.git("rev-parse", "HEAD")

    def test_direct_push(self):
        rows = matrix(self.root, "push", self.code, self.base)["include"]
        self.assertEqual(rows, [dict(sha=self.code, base=self.base, coverage=True)])

    def test_multi_push_includes_each_commit_with_own_parent(self):
        rows = matrix(self.root, "push", self.docs, self.base)["include"]
        self.assertEqual(rows, [
            dict(sha=self.code, base=self.base, coverage=True),
            dict(sha=self.docs, base=self.code, coverage=False),
        ])

    def test_pr_uses_merge_against_pr_base(self):
        rows = matrix(self.root, "pull_request", self.docs, self.base)["include"]
        self.assertEqual(rows, [dict(sha=self.docs, base=self.base, coverage=True)])

    def test_initial_branch_and_rewind_do_not_skip_head(self):
        for sha, before in [(self.base, "0" * 40), (self.code, self.docs)]:
            rows = matrix(self.root, "push", sha, before)["include"]
            self.assertEqual(rows[-1]["sha"], sha)

    def test_invalid_revision_fails_closed(self):
        with self.assertRaises(ValueError):
            matrix(self.root, "push", self.docs, "--all")


if __name__ == "__main__":
    unittest.main()
