"""Проверка плана CI и отчёта diff-coverage на локальной истории, без GitHub и SwiftPM."""

import io
import json
import os
import subprocess
import sys
import tempfile
from textwrap import dedent
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

import diff_coverage
from ci_commits import EMPTY_TREE, matrix, pushed_from_env


class GitFixture(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q", "-b", "main")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
             "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args],
            cwd=self.root, text=True, stderr=subprocess.DEVNULL
        ).strip()

    def commit(self, path, body):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(body)
        self.git("add", path)
        self.git("commit", "-qm", body.splitlines()[0] if body else path)
        return self.git("rev-parse", "HEAD")

    def plan(self, event, head, base, pushed=None):
        with redirect_stderr(io.StringIO()):
            return matrix(self.root, event, head, base, pushed)["include"]


class CommitMatrixTests(GitFixture):
    def setUp(self):
        super().setUp()
        self.base = self.commit("README.md", "base")
        self.code = self.commit("Example.swift", "let x = 1")
        self.docs = self.commit("README.md", "docs")

    def test_direct_push(self):
        rows = self.plan("push", self.code, self.base)
        self.assertEqual(rows, [dict(sha=self.code, base=self.base, coverage=True)])

    def test_multi_push_includes_each_commit_with_own_parent(self):
        rows = self.plan("push", self.docs, self.base)
        self.assertEqual(rows, [
            dict(sha=self.code, base=self.base, coverage=True),
            dict(sha=self.docs, base=self.code, coverage=False),
        ])

    def test_push_of_two_swift_commits_reports_each_against_its_parent(self):
        first = self.commit("myCoder/Sources/Core/A.swift", "let a = 1")
        second = self.commit("myCoder/Sources/Core/B.swift", "let b = 2")
        rows = self.plan("push", second, self.docs)
        self.assertEqual(rows, [
            dict(sha=first, base=self.docs, coverage=True),
            dict(sha=second, base=first, coverage=True),
        ])

    def test_pr_without_merge_commit_uses_event_base(self):
        rows = self.plan("pull_request", self.docs, self.base)
        self.assertEqual(rows, [dict(sha=self.docs, base=self.base, coverage=True)])

    def test_pr_merge_commit_compares_with_its_first_parent(self):
        self.git("checkout", "-q", "-b", "feature", self.docs)
        feature = self.commit("Docs.md", "only docs in the PR")
        self.git("checkout", "-q", "main")
        # База ушла вперёд Swift-коммитом уже после того, как событие
        # записало base.sha = self.docs.
        moved = self.commit("Later.swift", "let later = 1")
        self.git("merge", "-q", "--no-ff", "-m", "synthetic merge", feature)
        merge = self.git("rev-parse", "HEAD")
        rows = self.plan("pull_request", merge, self.docs)
        # Сравнение с первым родителем: чужой Later.swift не считается
        # изменением PR, поэтому покрытие Swift для него не требуется.
        self.assertEqual(rows, [dict(sha=merge, base=moved, coverage=False)])

    def test_first_push_of_branch_checks_head_against_its_parent(self):
        rows = self.plan("push", self.docs, "0" * 40)
        self.assertEqual(rows, [dict(sha=self.docs, base=self.code, coverage=False)])

    def test_first_push_of_root_commit_compares_with_empty_tree(self):
        rows = self.plan("push", self.base, "0" * 40)
        self.assertEqual(rows, [dict(sha=self.base, base=EMPTY_TREE, coverage=False)])

    def test_rewind_to_existing_sha_still_reports_head(self):
        rows = self.plan("push", self.code, self.docs)
        self.assertEqual(rows, [dict(sha=self.code, base=self.base, coverage=True)])

    def test_shallow_checkout_with_both_tips_cannot_publish_an_incomplete_matrix(self):
        self.git("branch", "previous-tip", self.base)
        checkout = self.root / "shallow-checkout"
        self.git("clone", "-q", "--no-local", "--depth", "1", str(self.root), str(checkout))
        self.git("-C", str(checkout), "fetch", "-q", "--depth", "1", "origin",
                 "previous-tip:refs/heads/previous-tip")
        for tip in (self.base, self.docs):
            self.assertEqual(self.git("-C", str(checkout), "cat-file", "-t", tip), "commit")
        self.assertEqual(self.git("-C", str(checkout), "rev-parse", "--is-shallow-repository"), "true")
        cli = Path(__file__).with_name("ci_commits.py")
        env = dict(os.environ, GITHUB_EVENT_NAME="push", GITHUB_SHA=self.docs,
                   BASE_SHA=self.base, PUSHED_SHAS=json.dumps([self.code, self.docs]))

        def run():
            return subprocess.run([sys.executable, "-B", str(cli)], cwd=checkout, env=env,
                                  text=True, capture_output=True, timeout=10)

        incomplete = run()
        self.assertNotEqual(incomplete.returncode, 0, incomplete.stdout)
        self.assertNotIn("matrix=", incomplete.stdout)
        self.assertIn("fetch-depth: 0", incomplete.stderr)

        # This is a local fixture remote. Once it has its full history, the
        # same event/checkout must produce both rows against their real parent.
        self.git("-C", str(checkout), "fetch", "-q", "--unshallow", "origin")
        complete = run()
        self.assertEqual(complete.returncode, 0, complete.stderr)
        self.assertEqual(json.loads(complete.stdout.removeprefix("matrix=")), {"include": [
            dict(sha=self.code, base=self.base, coverage=True),
            dict(sha=self.docs, base=self.code, coverage=False),
        ]})

    def test_force_push_with_known_before_reports_only_new_commits(self):
        self.git("checkout", "-q", "-b", "rewrite", self.code)
        replaced = self.commit("Replaced.swift", "let r = 1")
        rows = self.plan("push", replaced, self.docs)
        self.assertEqual(rows, [dict(sha=replaced, base=self.code, coverage=True)])

    def test_force_push_with_lost_before_uses_event_commit_list(self):
        lost = "f" * 40  # прежней вершины нет ни в одной ветке checkout
        first = self.commit("One.swift", "let one = 1")
        second = self.commit("Two.md", "two")
        rows = self.plan("push", second, lost, pushed=[first, second])
        self.assertEqual(rows, [
            dict(sha=first, base=self.docs, coverage=True),
            dict(sha=second, base=first, coverage=False),
        ])

    def test_force_push_missing_intermediate_commit_cannot_publish_matrix(self):
        first = self.commit("First.swift", "let first = 1")
        omitted = self.commit("Omitted.swift", "let omitted = 2")
        head = self.commit("Last.md", "last")
        lost = "f" * 40
        cli = Path(__file__).with_name("ci_commits.py")

        def run(revisions):
            env = dict(os.environ, GITHUB_EVENT_NAME="push", GITHUB_SHA=head,
                       BASE_SHA=lost, PUSHED_SHAS=json.dumps(revisions))
            return subprocess.run([sys.executable, "-B", str(cli)],
                                  cwd=self.root, env=env, capture_output=True,
                                  text=True, timeout=10)

        incomplete = run([first, head])
        self.assertNotEqual(incomplete.returncode, 0, incomplete.stdout)
        self.assertNotIn("matrix=", incomplete.stdout)
        self.assertIn(omitted, incomplete.stderr)

        recovered = run([first, omitted, head])
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assertEqual(json.loads(recovered.stdout.removeprefix("matrix=")), {"include": [
            dict(sha=first, base=self.docs, coverage=True),
            dict(sha=omitted, base=first, coverage=True),
            dict(sha=head, base=omitted, coverage=False),
        ]})

    def test_force_push_cannot_omit_an_intermediate_commit_on_a_merge_path(self):
        self.git("checkout", "-q", "-b", "new-feature", self.docs)
        first = self.commit("First.swift", "let first = 1")
        omitted = self.commit("Omitted.swift", "let omitted = 2")
        self.git("checkout", "-q", "main")
        parallel = self.commit("Main.md", "parallel")
        self.git("merge", "-q", "--no-ff", "-m", "merge new feature", omitted)
        merge = self.git("rev-parse", "HEAD")
        with self.assertRaisesRegex(ValueError, omitted):
            self.plan("push", merge, "f" * 40, pushed=[first, parallel, merge])
        self.assertEqual(self.plan("push", merge, "f" * 40, pushed=[first, parallel, omitted, merge]), [
            dict(sha=first, base=self.docs, coverage=True),
            dict(sha=parallel, base=self.docs, coverage=False),
            dict(sha=omitted, base=first, coverage=True),
            dict(sha=merge, base=parallel, coverage=True),
        ])

    def test_force_push_allows_unannounced_ancestry_that_may_precede_the_push(self):
        self.git("checkout", "-q", "-b", "existing-side", self.docs)
        side = self.commit("Side.md", "existing side")
        self.git("checkout", "-q", "main")
        first = self.commit("First.swift", "let first = 1")
        self.git("merge", "-q", "--no-ff", "-m", "merge existing side", side)
        merge = self.git("rev-parse", "HEAD")
        # The other parent is not a descendant of an announced-new commit,
        # so the lost previous tip might already have included it.
        self.assertEqual(self.plan("push", merge, "f" * 40, pushed=[first, merge]), [
            dict(sha=first, base=self.docs, coverage=True),
            dict(sha=merge, base=first, coverage=False),
        ])

    def test_force_push_with_lost_before_and_no_list_is_not_attested(self):
        with self.assertRaises(ValueError):
            self.plan("push", self.code, "e" * 40, pushed=[])

    def test_force_push_list_without_head_is_not_completed_by_guessing(self):
        with self.assertRaisesRegex(ValueError, self.docs):
            self.plan("push", self.docs, "e" * 40, pushed=[self.code])

    def test_force_push_with_unavailable_announced_commit_cannot_publish_matrix(self):
        cli = Path(__file__).with_name("ci_commits.py")
        missing = "b" * 40
        env = dict(os.environ, GITHUB_EVENT_NAME="push", GITHUB_SHA=self.docs,
                   BASE_SHA="f" * 40, PUSHED_SHAS=json.dumps([self.code, missing, self.docs]))
        result = subprocess.run([sys.executable, "-B", str(cli)], cwd=self.root, env=env,
                                text=True, capture_output=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("matrix=", result.stdout)
        self.assertIn(missing, result.stderr)

    def test_force_push_mixed_event_json_does_not_drop_invalid_record(self):
        self.assertEqual(pushed_from_env(json.dumps([self.code, None, self.docs])), [])

    def test_force_push_rejects_announced_commit_outside_head_history(self):
        self.git("checkout", "-q", "-b", "unrelated", self.base)
        unrelated = self.commit("Other.swift", "let unrelated = 1")
        with self.assertRaisesRegex(ValueError, unrelated):
            self.plan("push", self.docs, "f" * 40, pushed=[unrelated, self.docs])

    def test_force_push_rejects_tag_object_as_announced_commit(self):
        self.git("tag", "-a", "fixture-tag", "-m", "not a commit object", self.code)
        tag_object = self.git("rev-parse", "fixture-tag")
        with self.assertRaisesRegex(ValueError, tag_object):
            self.plan("push", self.docs, "f" * 40, pushed=[tag_object, self.docs])

    def test_force_push_rejects_duplicate_announced_revision(self):
        with self.assertRaises(ValueError):
            self.plan("push", self.docs, "f" * 40, pushed=[self.code, self.code, self.docs])

    def test_invalid_revision_fails_closed(self):
        with self.assertRaises(ValueError):
            matrix(self.root, "push", self.docs, "--all")
        with self.assertRaises(ValueError):
            matrix(self.root, "push", "a" * 40, self.base)
        with self.assertRaises(ValueError):
            matrix(self.root, "workflow_dispatch", self.docs, self.base)

    def test_pushed_list_from_event_json(self):
        self.assertEqual(pushed_from_env('["%s"]' % self.code), [self.code])
        for raw in ["", "null", "{}", "not json", "[1, null]"]:
            self.assertEqual(pushed_from_env(raw), [])


class HostedCoverageStepTests(GitFixture):
    """Run the exact workflow shell against a real commit history, without Swift."""

    def setUp(self):
        super().setUp()
        workflow = Path(__file__).resolve().parents[1] / ".github/workflows/ci.yml"
        coverage_job = workflow.read_text(encoding="utf-8").split("\n  diff-coverage:\n", 1)[1]
        step = coverage_job.split("      - name: Diff coverage (", 1)[1]
        self.script = dedent(step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0])
        self.base = self.commit("README.md", "base")
        self.swift = self.commit("Sources/Calc.swift", "let value = 1")
        self.docs = self.commit("README.md", "new docs")
        self.runner = self.root / "runner-temp"
        self.runner.mkdir()
        bins = self.runner / "bin"
        bins.mkdir()
        self.executable(bins / "swift", '#!/bin/sh\n[ "$*" = "--version" ]\n')
        self.executable(self.root / "scripts/diff-coverage.sh", """#!/bin/sh
printf '%s:%s\n' "$THRESHOLD" "$1" >> "$RUNNER_TEMP/measurement"
echo 'fixture coverage result'
exit "$FIXTURE_STATUS"
""")

    def executable(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        path.chmod(0o755)

    def step(self, base, sha, changed, *, result=0, event="push"):
        env = dict(os.environ, BASE_SHA=base, TARGET_SHA=sha, SWIFT_CHANGED=changed,
                   GITHUB_EVENT_NAME=event, RUNNER_TEMP=str(self.runner),
                   PATH=f"{self.runner / 'bin'}:{os.environ['PATH']}", FIXTURE_STATUS=str(result))
        return subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", self.script],
                              cwd=self.root, env=env, capture_output=True, text=True, timeout=10)

    def assert_no_measurement(self, outcome):
        self.assertNotEqual(outcome.returncode, 0, outcome.stdout + outcome.stderr)
        self.assertFalse((self.runner / "measurement").exists())
        self.assertNotIn("Покрытие не требуется.", outcome.stdout)

    def test_wrong_checkout_cannot_claim_planned_sha(self):
        # Actual checkout is the docs descendant, not the measured Swift SHA.
        outcome = self.step(self.base, self.swift, "true")
        self.assert_no_measurement(outcome)
        self.assertIn("HEAD", outcome.stdout + outcome.stderr)

    def test_wrong_push_parent_cannot_generate_report(self):
        outcome = self.step(self.base, self.docs, "true")
        self.assert_no_measurement(outcome)
        self.assertIn("первым родителем HEAD", outcome.stdout + outcome.stderr)

    def test_no_swift_claim_is_checked_against_exact_git_diff(self):
        self.git("checkout", "-q", "--detach", self.swift)
        outcome = self.step(self.base, self.swift, "false")
        self.assert_no_measurement(outcome)
        self.assertIn("Swift", outcome.stdout + outcome.stderr)

    def test_real_docs_only_and_root_pair_can_attest_not_applicable(self):
        for base, sha in ((self.swift, self.docs), (EMPTY_TREE, self.base)):
            with self.subTest(sha=sha):
                self.git("checkout", "-q", "--detach", sha)
                outcome = self.step(base, sha, "false")
                self.assertEqual(outcome.returncode, 0, outcome.stdout + outcome.stderr)
                self.assertIn(f"{base} -> {sha}", outcome.stdout)
                self.assertIn("Покрытие не требуется.", outcome.stdout)
                self.assertFalse((self.runner / "measurement").exists())

    def test_covered_step_keeps_threshold_and_cannot_hide_failure_behind_tee(self):
        self.git("checkout", "-q", "--detach", self.swift)
        outcome = self.step(self.base, self.swift, "true", result=1)
        self.assertEqual(outcome.returncode, 1, outcome.stdout + outcome.stderr)
        self.assertEqual((self.runner / "measurement").read_text(), f"95:{self.base}\n")
        self.assertIn("fixture coverage result", (self.runner / "diff-coverage.txt").read_text())

    def test_pr_keeps_explicit_base(self):
        outcome = self.step(self.base, self.docs, "true", event="pull_request")
        self.assertEqual(outcome.returncode, 0, outcome.stdout + outcome.stderr)
        self.assertEqual((self.runner / "measurement").read_text(), f"95:{self.base}\n")


    def test_pr_step_uses_planned_merge_parent_even_when_event_base_is_old(self):
        self.git("checkout", "-q", "-b", "feature", self.docs)
        feature = self.commit("Sources/Feature.swift", "let feature = 1")
        self.git("checkout", "-q", "main")
        expected_parent = self.commit("Sources/Base.swift", "let base = 1")
        self.git("merge", "-q", "--no-ff", "-m", "synthetic merge", feature)
        merged = self.git("rev-parse", "HEAD")
        [planned] = matrix(self.root, "pull_request", merged, self.docs)["include"]
        self.assertEqual(planned, dict(sha=merged, base=expected_parent, coverage=True))
        outcome = self.step(planned["base"], planned["sha"], "true", event="pull_request")
        self.assertEqual(outcome.returncode, 0, outcome.stdout + outcome.stderr)
        self.assertEqual((self.runner / "measurement").read_text(), f"95:{expected_parent}\n")

class DiffCoverageReportTests(GitFixture):
    """Намеренно непокрытая изменённая строка видна в отчёте и роняет порог."""

    def test_uncovered_changed_line_is_listed_and_fails_threshold(self):
        parent = self.commit("Sources/Calc.swift", "func a() {}\n")
        sha = self.commit("Sources/Calc.swift",
                          "func a() {}\nfunc b() {\n    let unused = 1\n}\n")
        diff = self.git("-c", "core.quotePath=false", "diff", "--unified=0",
                        parent, sha, "--", "*.swift")
        source = self.root / "Sources" / "Calc.swift"
        lcov = f"SF:{source}\nDA:1,3\nDA:2,1\nDA:3,0\nDA:4,1\nend_of_record\n"
        coverage = diff_coverage.parse_lcov(lcov)
        changed = diff_coverage.changed_lines(diff)
        self.assertEqual(changed, {"Sources/Calc.swift": {2, 3, 4}})
        rows, overall, passed = diff_coverage.report(coverage, changed, str(self.root), 95)
        self.assertFalse(passed)
        self.assertAlmostEqual(overall, 200 / 3)
        text = diff_coverage.render(rows, overall, 95)
        self.assertIn("Sources/Calc.swift: 2/3", text)
        self.assertIn("без покрытия: 3", text)

    def test_main_exit_code_follows_threshold(self):
        directory = Path(tempfile.mkdtemp(dir=self.root))
        (directory / "c.lcov").write_text(f"SF:{self.root}/X.swift\nDA:1,0\nend_of_record\n")
        (directory / "c.diff").write_text(
            "diff --git a/X.swift b/X.swift\n--- /dev/null\n+++ b/X.swift\n@@ -0,0 +1 @@\n+let x = 1\n")
        argv = ["--lcov", str(directory / "c.lcov"), "--diff", str(directory / "c.diff"),
                "--root", str(self.root), "--threshold", "95"]
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(diff_coverage.main(argv), 1)
            self.assertEqual(diff_coverage.main(argv + ["--threshold", "0"]), 0)
        self.assertIn("без покрытия: 1", output.getvalue())

    def test_selftest_passes(self):
        with redirect_stdout(io.StringIO()):
            diff_coverage.selftest()


if __name__ == "__main__":
    unittest.main()
