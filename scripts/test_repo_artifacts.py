#!/usr/bin/env python3
"""Exercise the artifact check against actual commits in disposable Git repositories."""

import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


CHECK = Path(__file__).with_name("check_repo_artifacts.py").resolve()


class RepoArtifactTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="mycoder-artifact-proof-")
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.env = os.environ.copy()
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            self.env.pop(key, None)
        self.env.update(
            GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_DEFAULT_HASH="sha1",
            GIT_AUTHOR_NAME="Fixture", GIT_AUTHOR_EMAIL="fixture@example.invalid",
            GIT_COMMITTER_NAME="Fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid",
        )
        self.git("init", "-q")
        self.put(".gitignore", "*.db\n*.sqlite3\n.repowise/\n")
        self.put("docs/evidence.md", "SQLite format 3 is the database signature.\n")
        self.put("site/assets/hero-loop.mp4", b"\0\0\0\x20ftypisom" + bytes(80))
        self.commit("Intentional documentation and media", ".")

    def put(self, name, value):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(value.encode() if isinstance(value, str) else value)

    def database(self, name):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with sqlite3.connect(path) as connection:
            connection.execute("CREATE TABLE fixture_marker (value TEXT)")
            connection.execute("INSERT INTO fixture_marker VALUES ('fixture payload should never be printed')")
        return path

    def wal_bytes(self, page_size):
        with tempfile.TemporaryDirectory(dir=self.root) as tmp:
            source = Path(tmp) / "runtime"
            connection = sqlite3.connect(source)
            try:
                connection.execute(f"PRAGMA page_size = {page_size}")
                self.assertEqual(connection.execute("PRAGMA journal_mode = WAL").fetchone(), ("wal",))
                self.assertEqual(connection.execute("PRAGMA page_size").fetchone(), (page_size,))
                connection.execute("CREATE TABLE fixture_marker (value TEXT)")
                connection.execute("INSERT INTO fixture_marker VALUES ('fixture payload should never be printed')")
                connection.commit()
                # SQLite removes the WAL on close; capture these real bytes while it is live.
                data = source.with_name("runtime-wal").read_bytes()
            finally:
                connection.close()
        self.assertGreater(len(data), 32)
        self.assertIn(b"fixture payload", data)
        return data

    def rollback_journal_bytes(self, page_size):
        with tempfile.TemporaryDirectory(dir=self.root) as tmp:
            source = Path(tmp) / "runtime"
            connection = sqlite3.connect(source)
            try:
                connection.execute(f"PRAGMA page_size = {page_size}")
                self.assertEqual(connection.execute("PRAGMA journal_mode = DELETE").fetchone(), ("delete",))
                self.assertEqual(connection.execute("PRAGMA page_size").fetchone(), (page_size,))
                connection.execute("PRAGMA synchronous = FULL")
                connection.execute("PRAGMA cache_size = 4")
                connection.execute("PRAGMA cache_spill = ON")
                connection.execute("CREATE TABLE fixture_marker (value BLOB)")
                marker = b"fixture payload should never be printed"
                payload = marker.ljust(page_size // 2, b"p")
                connection.executemany("INSERT INTO fixture_marker VALUES (?)", [(payload,)] * 32)
                connection.commit()
                connection.execute("BEGIN IMMEDIATE")
                # Dirty more pages than the cache to flush a complete journal
                # header before capturing the synthetic transaction's preimages.
                connection.execute("UPDATE fixture_marker SET value = zeroblob(length(value))")
                data = source.with_name("runtime-journal").read_bytes()
                connection.rollback()
                self.assertEqual(connection.execute("SELECT value FROM fixture_marker LIMIT 1").fetchone(), (payload,))
            finally:
                connection.close()
        self.assertGreater(len(data), page_size)
        self.assertIn(marker, data)
        return data

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, env=self.env, text=True)

    def commit(self, message, *paths):
        self.git("add", "-f", "--", *paths)
        self.git("commit", "-qm", message)
        return self.git("rev-parse", "HEAD").strip()

    def check(self, *args, stdin=""):
        return subprocess.run(
            [sys.executable, "-B", str(CHECK), *args], cwd=self.root, env=self.env,
            text=True, input=stdin, capture_output=True, timeout=10,
        )

    def test_clean_tree_allows_source_media_and_uncommitted_local_sqlite(self):
        self.database("local-only.sqlite3")
        self.assertEqual(self.git("check-ignore", "local-only.sqlite3").strip(), "local-only.sqlite3")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_ignore_can_be_forced_but_committed_sqlite_is_rejected(self):
        name = "temporary cache.sqlite3"
        self.database(name)
        self.assertEqual(self.git("check-ignore", name).strip(), name)
        self.commit("Forced scratch cache", name)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(f"бинарная база SQLite: {name!r}", result.stderr)
        self.assertNotIn("fixture payload", result.stderr)

    def test_real_extensionless_database_and_named_sidecar_are_rejected(self):
        bare = "docs/cache without extension"
        self.database(bare)
        self.put("docs/test.db-wal", b"fixture")
        self.commit("Unintended runtime outputs", bare, "docs/test.db-wal")
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(f"бинарная база SQLite: {bare!r}", result.stderr)
        self.assertIn("локальный кэш или журнал SQLite: 'docs/test.db-wal'", result.stderr)

    def test_real_wal_is_rejected_for_extensionless_database_and_neutral_name(self):
        paths = ("test-fixture/runtime-wal", "docs/neutral-name")
        for name, page_size in zip(paths, (1024, 65536)):
            self.put(name, self.wal_bytes(page_size))
        self.commit("Force-added real SQLite journals", *paths)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for name in paths:
            self.assertIn(f"бинарный журнал SQLite (WAL): {name!r}", result.stderr)
        self.assertNotIn("fixture payload", result.stdout + result.stderr)

    def test_wal_magic_without_a_full_supported_header_is_allowed(self):
        header = self.wal_bytes(4096)[:32]
        lookalikes = (
            header[:31],  # Magic, version and page size alone are not the full header.
            header[:4] + (3007001).to_bytes(4, "big") + header[8:],
            header[:8] + (768).to_bytes(4, "big") + header[12:],
        )
        names = [f"docs/evidence-{index}.bin" for index in range(len(lookalikes))]
        for name, data in zip(names, lookalikes):
            self.put(name, data)
        self.commit("Benign header snippets for documentation", *names)
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_sqlite_rollback_journal_with_database_pages_is_rejected(self):
        paths = ("test-fixture/runtime-journal", "docs/snapshot")
        for name, page_size in zip(paths, (1024, 4096)):
            self.put(name, self.rollback_journal_bytes(page_size))
        self.commit("Accidentally included SQLite rollback snapshots", *paths)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for name in paths:
            self.assertIn(f"бинарный журнал отката SQLite: {name!r}", result.stderr)
        self.assertNotIn("fixture payload", result.stdout + result.stderr)

    def test_rollback_header_examples_without_database_pages_are_allowed(self):
        journal = self.rollback_journal_bytes(1024)
        sector_size = int.from_bytes(journal[20:24], "big")
        self.assertGreaterEqual(sector_size, 32)
        # The incomplete samples are docs examples, not saved database pages.
        # Pad the invalid-field examples to exercise field and size checks separately.
        header_sector = journal[:sector_size]
        invalid_sector = header_sector[:20] + (33).to_bytes(4, "big") + header_sector[24:] + bytes(2048)
        invalid_page = header_sector[:24] + (768).to_bytes(4, "big") + header_sector[28:] + bytes(2048)
        for idx, sample in enumerate((header_sector[:24], header_sector, invalid_sector, invalid_page)):
            self.put(f"docs/journal-header-sample-{idx}.bin", sample)
        self.commit("Documented incomplete header samples", "docs")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tool_directory_is_rejected_without_reading_its_payload(self):
        name = ".repowise/index/state.txt"
        self.put(name, "fixture payload should never be printed")
        self.commit("Forced tool index", name)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(f"локальный кэш или журнал SQLite: {name!r}", result.stderr)
        self.assertNotIn("fixture payload", result.stderr)

    def test_chat_export_path_is_ignored_and_force_added_blobs_are_rejected(self):
        self.put(".gitignore", (CHECK.parents[1] / ".gitignore").read_bytes())
        allowed = ("docs/chat_export-format.md", "docs/archive/chat_export/schema-example.json",
                   "examples/docs/chat_export/example.json")
        for path in allowed:
            self.put(path, "Synthetic documentation and format examples")
        self.commit("Ordinary docs can refer to the export format", ".gitignore", *allowed)
        self.assertEqual(self.check().returncode, 0)
        exports = ("docs/chat_export/opencode-api.json", "docs/chat_export/.workbuddy-ai/export.json")
        for path in exports:
            self.put(path, '{"fixture": "synthetic export body must not be printed"}')
        self.assertEqual(self.git("check-ignore", exports[0]).strip(), exports[0])
        self.commit("Synthetic local export was accidentally force-added", *exports)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for path in exports:
            self.assertIn(f"локальная выгрузка чата: {path!r}", result.stderr)
        for path in allowed:
            self.assertNotIn(path, result.stderr)
        self.assertNotIn("synthetic export body", result.stdout + result.stderr)

    def test_forced_build_outputs_are_rejected_without_rejecting_similar_sources(self):
        names = (
            ".build/debug/myCoder",
            "example/.build-concurrency-audit/output",
            "example/.swiftpm/cache/index",
            "example/DerivedData/Build/Products/myCoder",
            "myCoder.app/Contents/MacOS/myCoder",
        )
        allowed = "docs/myCoder.application.md"
        with (self.root / ".gitignore").open("a") as rules:
            rules.write(".build/\n.build-concurrency-audit/\n.swiftpm/\nDerivedData/\nmyCoder.app/\n")
        self.put(allowed, "Notes about the packaged app")
        for name in names:
            self.put(name, bytes(range(32)))
            self.assertEqual(self.git("check-ignore", name).strip(), name)
        self.commit("Allowed source name", ".gitignore", allowed)
        self.assertEqual(self.check().returncode, 0)
        self.commit("Force-added ignored build outputs", *names)
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for name in names:
            self.assertIn(f"локальный результат сборки: {name!r}", result.stderr)
        self.assertNotIn(allowed, result.stderr)

    def test_case_variations_of_known_artifacts_are_rejected_on_every_filesystem(self):
        allowed = ("docs/DerivedData-guide.md", "docs/.BUILD-guide/sample.swift",
                   "docs/repowise-notes.md", "examples/myCoder.application.md",
                   "docs/.workbuddy-ai/notes.md")
        caches = ("scratch/.RePoWiSe/index.bin", "scratch/.CoDeGrApH/index.bin",
                  "scratch/.MYCODER/state.txt", "tmp/__PYCACHE__/state.bin")
        builds = ("scratch/.BUILD/debug/myCoder", "scratch/.BUILD-Concurrency-Audit/output",
                  "scratch/.SWIFTPM/cache/index", "scratch/DERIVEDdata/Build/output",
                  "scratch/MYCODER.APP/Contents/Info.plist")
        for path in allowed:
            self.put(path, "Synthetic documentation and source")
        self.commit("Neighboring documentation and source names are allowed", *allowed)
        self.assertEqual(self.check().returncode, 0)
        # Use a repository without docs/chat_export: on case-folding volumes
        # Git can drop the upper-case path if both spellings are staged together.
        export = "docs/CHAT_EXPORT/renamed.json"
        paths = caches + builds + (export,)
        for path in paths:
            self.put(path, "synthetic marker body must not be printed")
        self.commit("Tool, build, and export paths with changed capitalization", *paths)
        self.assertIn(export, self.git("ls-files").splitlines())
        result = self.check()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for path in caches:
            self.assertIn(f"локальный кэш или журнал SQLite: {path!r}", result.stderr)
        for path in builds:
            self.assertIn(f"локальный результат сборки: {path!r}", result.stderr)
        self.assertIn(f"локальная выгрузка чата: {export!r}", result.stderr)
        for path in allowed:
            self.assertNotIn(path, result.stderr)
        self.assertNotIn("synthetic marker body", result.stdout + result.stderr)

    def test_add_then_remove_in_one_push_still_checks_the_introducing_commit(self):
        path = self.database("runtime")
        introduced = self.commit("Unintended temporary data", "runtime")
        path.unlink()
        removed = self.commit("Remove temporary data", "runtime")
        self.assertEqual(self.check().returncode, 0)
        matrix = json.dumps({"include": [{"sha": sha} for sha in (introduced, removed)]})
        result = self.check("--ci-matrix", stdin=matrix)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(introduced, result.stderr)
        self.assertNotIn(removed, result.stderr)

    def test_missing_revision_and_bad_matrix_fail_closed(self):
        self.assertEqual(self.check("missing-ref").returncode, 2)
        for matrix in ("{}", '{"include":[]}', '{"include":[{"sha":"HEAD"}]}'):
            with self.subTest(matrix=matrix):
                self.assertEqual(self.check("--ci-matrix", stdin=matrix).returncode, 2)


if __name__ == "__main__":
    unittest.main()
