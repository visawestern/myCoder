"""Проверка стража фактов README/ТЗ (книга, п. 9.1) без Swift и сети."""

import os
import re
import subprocess
import tempfile
import unittest
from collections import Counter
from pathlib import Path

from gen_project_facts import (ARCH_END, ARCH_START, check_architecture, check_docs_index, check_document,
                               check_target_count, check_test_runner, compare_facts,
                               package_facts, readme_summary, refresh_architecture, refresh_summary)

PACKAGE = '''// swift-tools-version: 5.9
let package = Package(
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Core", path: "a",
                swiftSettings: [.unsafeFlags(["-strict-concurrency=complete"])]),
        .target(name: "UI", path: "b"),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "myCoderManualTests", dependencies: ["UI"])
    ]
)
'''

GOOD_DOC = "Требуется macOS 26, манифест `swift-tools-version: 5.9`. Сборка: `./build-app.sh`."


class ProjectFactsTests(unittest.TestCase):
    def setUp(self):
        self.facts = package_facts(PACKAGE)

    def test_package_facts_read_the_manifest(self):
        self.assertEqual(self.facts["swiftToolsVersion"], "5.9")
        self.assertEqual(self.facts["minimumMacOS"], "26.0")
        self.assertIsNone(self.facts["swiftLanguageMode"])
        self.assertEqual(self.facts["modules"], ["Core", "CoreTests", "UI", "myCoderManualTests"])
        self.assertEqual(self.facts["automaticTestTargets"], ["CoreTests"])
        self.assertEqual(self.facts["strictConcurrencyTargets"], ["Core"])

    def test_swift6_targets_include_only_enabled_settings(self):
        manifest = PACKAGE.replace('path: "b"', 'path: "b", swiftSettings: swift6OptInSettings')
        self.assertEqual(package_facts(manifest)["strictConcurrencyTargets"], ["Core"])
        shared = "let swift6OptInSettings: [SwiftSetting] = [.swiftLanguageMode(.v6)]\n"
        self.assertEqual(package_facts(shared + manifest)["strictConcurrencyTargets"], ["Core", "UI"])

    def test_current_document_passes(self):
        self.assertEqual(check_document("README.md", GOOD_DOC, self.facts, lambda _: True), [])

    def test_stale_tools_version_and_platform_fail(self):
        stale = "Требуется macOS 14, манифест `swift-tools-version: 5.7`."
        problems = check_document("README.md", stale, self.facts, lambda _: True)
        self.assertEqual(len(problems), 2)

    def test_claimed_swift6_mode_fails_but_negation_passes(self):
        claim = GOOD_DOC + " Пакет собирается в режиме Swift 6."
        self.assertTrue(check_document("ТЗ", claim, self.facts, lambda _: True))
        for negation in (" Режим Swift 6 не включён.", " Swift 6 language mode is not enabled."):
            self.assertEqual(check_document("ТЗ", GOOD_DOC + negation, self.facts, lambda _: True), [])

    def test_missing_script_or_doc_fails(self):
        text = GOOD_DOC + " Запусти `./scripts/gone.sh`, см. docs/OLD.md."
        problems = check_document("README.md", text, self.facts, lambda path: path == "build-app.sh")
        self.assertEqual(len(problems), 2)

    def test_target_count_and_test_runner(self):
        self.assertTrue(check_target_count("(3 таргетов)", self.facts))
        self.assertEqual(check_target_count("(4 таргетов)", self.facts), [])
        self.assertEqual(check_test_runner("AUTOMATIC_TARGETS='CoreTests'", self.facts), [])
        self.assertTrue(check_test_runner("AUTOMATIC_TARGETS='CoreTests|UITests'", self.facts))

    def test_readme_summary_updates_only_its_line(self):
        facts = dict(self.facts, sourceFiles=105, sourceLines=1000, testAttributes=40, testSuites=20)
        original = "Heading\n<!-- project-facts --> stale\nFooter\n"
        result = refresh_summary(original, facts)
        self.assertEqual(result, "Heading\n" + readme_summary(facts) + "\nFooter\n")
        self.assertIn("4 SwiftPM targets", result)
        self.assertIn("1,000 source lines", result)
        self.assertEqual(refresh_summary(result, facts), result)
        for invalid in ("Heading", original * 2):
            with self.assertRaises(ValueError):
                refresh_summary(invalid, facts)

    def test_architecture_mirrors_paths_and_dependencies_not_just_counts(self):
        before = self.facts
        text = f"Before\n{ARCH_START}\n{ARCH_END}\nAfter\n"
        generated = refresh_architecture(text, before)
        self.assertEqual(check_architecture(generated, before), [])
        self.assertIn("| `CoreTests` | `testTarget` | `Tests/CoreTests` | `Core` |", generated)
        self.assertTrue(generated.startswith("Before\n"))
        self.assertTrue(generated.endswith("After\n"))
        changed = package_facts(PACKAGE.replace('dependencies: ["Core"]', 'dependencies: ["UI"]'))
        self.assertEqual(changed["modules"], before["modules"])
        self.assertTrue(check_architecture(generated, changed))
        self.assertEqual(check_architecture(refresh_architecture(generated, changed), changed), [])
        stored = dict(before, sourceFiles=1, sourceLines=2, testAttributes=3, testSuites=4)
        live = dict(stored, targetGraph=changed["targetGraph"])
        self.assertEqual(compare_facts(live, stored),
                         ["targetGraph: в project-facts.json расходятся определения: CoreTests"])
        for invalid in ("Before only", text + text, text.replace(ARCH_END, "")):
            self.assertTrue(check_architecture(invalid, before))
            with self.assertRaises(ValueError):
                refresh_architecture(invalid, before)

    def test_architecture_knows_products_paths_and_ignores_commented_out_targets(self):
        text = PACKAGE.replace('.target(name: "UI", path: "b")', '''
          // .target(name: "Ignored")
          /* .target(name: "AlsoIgnored") */
          .target(name: "UI", dependencies: [.byName(name: "Core"),
                    .product(name: "SQLite", package: "SQLite.swift"),], path: "b")
        ''')
        graph = package_facts(text)["targetGraph"]
        self.assertEqual(len(graph), 4)
        self.assertEqual(graph[1], {"name": "UI", "kind": "target", "path": "b",
                                   "dependencies": ["Core", "SQLite (SQLite.swift)"]})
        with self.assertRaisesRegex(ValueError, "неизвестная форма зависимости"):
            package_facts(text.replace('.byName(name: "Core")', 'makeDependency()'))

    def test_improvement_book_fallback_tracks_verified_cards(self):
        book = (Path(__file__).resolve().parents[1] / "docs/audit/myCoder-improvement-book.html").read_text(encoding="utf-8")
        article_ids = re.findall(r'<article class="item"[^>]* data-item="([0-9.]+)"', book)
        proofs = re.findall(r'<div class="audit-proof" data-outcome="([a-z]+)" data-audit-id="([0-9.]+)"', book)
        self.assertGreater(len(article_ids), 0)
        self.assertEqual(len(article_ids), len(set(article_ids)), "IDs карточек должны быть уникальны")
        self.assertCountEqual(article_ids, [item for _, item in proofs])
        counts = Counter(outcome for outcome, _ in proofs)
        statuses = {"met", "partial", "untested", "open"}
        self.assertLessEqual(set(counts), statuses)
        verified, total = counts["met"], len(article_ids)
        for expected in (
            f'id="audit-sidebar">Подтверждено: {verified}/{total}<',
            f'id="checked-report" data-audit-count="{verified}"',
            f'id="audit-headline">Подтверждено {verified} из {total} критериев.<',
        ):
            self.assertTrue(expected in book, f"Устарела сводка книги: {expected}")
        fallbacks = re.findall(r'<b data-count-outcome="([a-z]+)">([0-9]+)</b>', book)
        self.assertCountEqual(fallbacks, [(status, str(counts[status])) for status in statuses])

    def test_counters_allow_five_percent(self):
        stored = dict(self.facts, sourceFiles=100, sourceLines=1000, testAttributes=40, testSuites=20)
        live = dict(stored, sourceFiles=105)
        self.assertEqual(compare_facts(live, stored), [])
        self.assertEqual(len(compare_facts(dict(stored, sourceFiles=106), stored)), 1)


class DocsIndexTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="mycoder-docs-index-")
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.git("init", "-q")
        self.put("README.md")
        self.put("docs/Current Guide.md")
        self.put("docs/archive/report.md")
        self.put("docs/README.md", """# Project index

| [Current](Current%20Guide.md#build) | Active |
| [Archive](archive/) | Historical |
| [Project](../README.md) | Root |
[External](https://example.invalid/no-fetch), [Local section](#project-index).
""")
        self.git("add", "--", "README.md", "docs")

    def git(self, *args):
        env = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        return subprocess.run(["git", "-C", str(self.root), *args], env=env,
                              capture_output=True, text=True, check=True)

    def put(self, name, text="File contents are not needed by the index checker"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def test_tracked_root_files_and_relative_links_pass(self):
        self.put("docs/local-notes.md")
        self.assertEqual(check_docs_index(self.root), [])

    def test_unindexed_staged_root_document_fails(self):
        self.put("docs/unindexed-report.md")
        self.git("add", "--", "docs/unindexed-report.md")
        self.assertEqual(check_docs_index(self.root),
                         ["docs/README.md: нет ссылки на docs/unindexed-report.md"])

    def test_broken_relative_links_fail_even_if_local_files_exist(self):
        self.put("docs/untracked.md")
        with (self.root / "docs/README.md").open("a", encoding="utf-8") as index:
            index.write("[Untracked](untracked.md) [Missing](archive/gone.md) "
                        "[Not a directory](Current%20Guide.md/)\n")
        self.assertCountEqual(check_docs_index(self.root), [
            "docs/README.md: цель ссылки не отслеживается: untracked.md",
            "docs/README.md: цель ссылки не отслеживается: archive/gone.md",
            "docs/README.md: цель ссылки не отслеживается: Current%20Guide.md/",
        ])

    def test_commented_out_root_link_does_not_count(self):
        index = self.root / "docs/README.md"
        index.write_text(index.read_text(encoding="utf-8").replace(
            "| [Current](Current%20Guide.md#build) | Active |",
            "<!--\n| [Current](Current%20Guide.md#build) | Active |\n-->",
        ), encoding="utf-8")
        self.assertEqual(check_docs_index(self.root),
                         ["docs/README.md: нет ссылки на docs/Current Guide.md"])

    def test_commented_out_broken_link_is_ignored(self):
        with (self.root / "docs/README.md").open("a", encoding="utf-8") as index:
            index.write("<!-- [Removed](archive/gone.md) -->\n")
        self.assertEqual(check_docs_index(self.root), [])

    def test_fenced_root_link_does_not_count(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        for example in (
            "````markdown\n```\n~~~\n" + row + "\n````",
            "  ~~~markdown\n" + row + "\n  ~~~~",
            "~~~markdown\n" + row,
        ):
            with self.subTest(example=example):
                # Move the example to EOF so the unclosed fence does not hide
                # unrelated links used by the fixture.
                index.write_text(original.replace(row + "\n", "") + "\n" + example,
                                 encoding="utf-8")
                self.assertEqual(check_docs_index(self.root),
                                 ["docs/README.md: нет ссылки на docs/Current Guide.md"])

    def test_stale_example_links_do_not_hide_or_add_visible_errors(self):
        index = self.root / "docs/README.md"
        with index.open("a", encoding="utf-8") as stream:
            stream.write("\n```markdown\n[Removed](archive/gone.md)\n<!--\n```\n"
                         "\n<!--\n~~~markdown\n-->\n"
                         "[Visible](archive/still-missing.md)\n")
        self.assertEqual(check_docs_index(self.root), [
            "docs/README.md: цель ссылки не отслеживается: archive/still-missing.md",
        ])

    def test_inline_code_link_does_not_count(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        for example in (
            "| `[Current](Current%20Guide.md#build)` | Example |",
            "| ```[Current](Current%20Guide.md#build) `x` ``y````z``` | Example |",
        ):
            with self.subTest(example=example):
                index.write_text(original.replace(row, example), encoding="utf-8")
                self.assertEqual(check_docs_index(self.root),
                                 ["docs/README.md: нет ссылки на docs/Current Guide.md"])

    def test_inline_examples_do_not_hide_or_add_visible_errors(self):
        index = self.root / "docs/README.md"
        with index.open("a", encoding="utf-8") as stream:
            stream.write("Example `[Removed](archive/gone.md)` and literal `<!--`: "
                         "[Visible](archive/still-missing.md)\n")
        self.assertEqual(check_docs_index(self.root), [
            "docs/README.md: цель ссылки не отслеживается: archive/still-missing.md",
        ])

    def test_inline_mask_preserves_real_code_labels_and_destinations(self):
        self.put("docs/Guide [v].md")
        self.put("docs/archive/Guide`.md")
        self.put("docs/archive/Other`.md")
        self.git("add", "--", "docs/Guide [v].md", "docs/archive/Guide`.md", "docs/archive/Other`.md")
        index = self.root / "docs/README.md"
        with index.open("a", encoding="utf-8") as stream:
            stream.write("[`Guide [v]`](Guide%20%5Bv%5D.md) "
                         "[`Destination`](archive/Guide`.md) [Other](archive/Other`.md)\n")
        self.assertEqual(check_docs_index(self.root), [])

    def test_escaped_backtick_does_not_hide_link(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        index.write_text(original.replace(row, r"| \`[Current](Current%20Guide.md#build)` | Active |"),
                         encoding="utf-8")
        self.assertEqual(check_docs_index(self.root), [])

    def test_unmatched_image_opener_does_not_hide_a_link(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        index.write_text(original.replace(row, "![literal " + row), encoding="utf-8")
        self.assertEqual(check_docs_index(self.root), [])

    def test_forward_scan_with_many_unmatched_openers(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        index.write_text(original.replace(row, "[" * 20_000 + "\n" + "[" * 20_000 + row),
                         encoding="utf-8")
        self.assertEqual(check_docs_index(self.root), [])

    def test_bracket_escape_does_not_restart_or_close_label(self):
        index = self.root / "docs/README.md"
        original = index.read_text(encoding="utf-8")
        row = "| [Current](Current%20Guide.md#build) | Active |"
        example = r"| ![picture](unused.png) [Current \[v\]](Current%20Guide.md#build) | Active |"
        index.write_text(original.replace(row, example), encoding="utf-8")
        self.assertEqual(check_docs_index(self.root), [])

    def test_symlink_index_is_refused_without_reading_its_target(self):
        self.put("private-placeholder.md", "Synthetic unrelated file")
        index = self.root / "docs/README.md"
        index.unlink()
        index.symlink_to("../private-placeholder.md")
        self.assertEqual(check_docs_index(self.root),
                         ["docs/README.md: индекс должен быть обычным файлом"])

    def test_git_failure_is_not_a_clean_index(self):
        with tempfile.TemporaryDirectory(prefix="mycoder-no-repo-") as outside:
            problems = check_docs_index(Path(outside))
        self.assertEqual(problems, ["docs/README.md: не удалось получить список файлов Git"])


if __name__ == "__main__":
    unittest.main()
