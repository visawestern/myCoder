#!/usr/bin/env python3
"""Read-only guard against committing local state, builds, SQLite, or chat exports."""

import argparse
import json
import os
import re
import subprocess
import sys


CACHE_PARTS = {b".repowise", b".codegraph", b".mycoder", b"__pycache__"}
CHAT_EXPORT_PATH = (b"docs", b"chat_export")
# Known artifact names are ASCII and may be spelled differently on a
# case-insensitive macOS volume. Compare them without altering reported paths.
BUILD_OUTPUT_DIRS = {b".build", b".build-concurrency-audit", b".swiftpm",
                     b"deriveddata", b"mycoder.app"}
SQLITE_SIDECARS = tuple(
    extension + suffix
    for extension in (b".db", b".sqlite", b".sqlite3")
    for suffix in (b"-wal", b"-shm", b"-journal")
)
SQLITE_HEADER = b"SQLite format 3\x00"
# https://sqlite.org/fileformat2.html#wal_file_format
WAL_HEADER_SIZE = 32
WAL_MAGICS = {b"\x37\x7f\x06\x82", b"\x37\x7f\x06\x83"}
WAL_FORMAT = 3007000
# https://sqlite.org/fileformat2.html#the_rollback_journal
ROLLBACK_HEADER_SIZE = 28
ROLLBACK_MAGIC = bytes.fromhex("d9 d5 05 f9 20 a1 63 d7")
CHUNK_SIZE = 65536


def git_output(*args):
    return subprocess.check_output(["git", *args], stderr=subprocess.PIPE)


def blobs(revision):
    tree = git_output("rev-parse", "--verify", "--end-of-options", revision + "^{tree}").strip()
    records = git_output("ls-tree", "-r", "-z", "--full-tree", "-l", tree.decode("ascii")).split(b"\0")
    for record in records:
        if not record:
            continue
        header, path = record.split(b"\t", 1)
        mode, obj_type, oid, size = header.split()
        if obj_type == b"blob":
            yield mode, oid, int(size), path


def sqlite_artifact_reason(process, oid, size):
    process.stdin.write(oid + b"\n")
    process.stdin.flush()
    if process.stdout.readline().split() != [oid, b"blob", str(size).encode("ascii")]:
        raise ValueError("не удалось подтвердить размер или тип объекта Git")

    head = process.stdout.read(min(size, WAL_HEADER_SIZE))
    remaining = size - len(head)
    # The batch protocol requires draining each blob; don't store or print it.
    while remaining:
        count = len(process.stdout.read(min(remaining, CHUNK_SIZE)))
        if count == 0:
            raise ValueError("неполный объект Git")
        remaining -= count
    if process.stdout.read(1) != b"\n":
        raise ValueError("неполное завершение объекта Git")
    if head.startswith(SQLITE_HEADER):
        return "бинарная база SQLite"
    # A renamed WAL can still contain entire database pages. Do not flag
    # incidental magic bytes in ordinary media without a complete header.
    if len(head) == WAL_HEADER_SIZE and head[:4] in WAL_MAGICS:
        version = int.from_bytes(head[4:8], "big")
        page_size = int.from_bytes(head[8:12], "big")
        if version == WAL_FORMAT and 512 <= page_size <= 65536 and (page_size & (page_size - 1)) == 0:
            return "бинарный журнал SQLite (WAL)"
    if len(head) >= ROLLBACK_HEADER_SIZE and head.startswith(ROLLBACK_MAGIC):
        sector_size = int.from_bytes(head[20:24], "big")
        page_size = int.from_bytes(head[24:28], "big")
        # A modern journal containing database data has a complete header
        # sector and at least one page record (page number, page, checksum).
        if (32 <= sector_size <= 65536 and (sector_size & (sector_size - 1)) == 0
                and 512 <= page_size <= 65536 and (page_size & (page_size - 1)) == 0
                and size >= sector_size + page_size + 8):
            return "бинарный журнал отката SQLite"
    return None


def inspect(revisions):
    checked = {}
    bad = 0
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        for revision in revisions:
            for mode, oid, size, path in blobs(revision):
                folded = path.lower()
                parts = folded.split(b"/")
                # Reject the old private export directory by path alone.
                if tuple(parts[:2]) == CHAT_EXPORT_PATH:
                    reason = "локальная выгрузка чата"
                # Keep the existing workspace-notes exception exact.
                elif b".workbuddy-ai" in path.split(b"/"):
                    continue
                elif CACHE_PARTS.intersection(parts) or folded.endswith(SQLITE_SIDECARS):
                    reason = "локальный кэш или журнал SQLite"
                elif BUILD_OUTPUT_DIRS.intersection(parts[:-1]):
                    reason = "локальный результат сборки"
                elif mode in (b"100644", b"100755") and size >= len(SQLITE_HEADER):
                    if oid not in checked:
                        checked[oid] = sqlite_artifact_reason(process, oid, size)
                    reason = checked[oid]
                else:
                    reason = None
                if reason:
                    print(f"{revision!r}: {reason}: {os.fsdecode(path)!r}", file=sys.stderr)
                    bad += 1
        process.stdin.close()
        if process.wait() != 0:
            raise ValueError("git cat-file завершился с ошибкой")
    return bad


def planned_revisions(stream):
    payload = json.load(stream)
    rows = payload.get("include") if isinstance(payload, dict) else None
    if not isinstance(rows, list) or not rows:
        raise ValueError("пустая или неверная матрица CI")
    shas = [row.get("sha") if isinstance(row, dict) else None for row in rows]
    if not all(isinstance(sha, str) and re.fullmatch(r"[0-9a-f]{40}", sha) for sha in shas):
        raise ValueError("ожидаются полные SHA коммитов матрицы CI")
    return list(dict.fromkeys(shas))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("revisions", metavar="TREE-ISH", nargs="*")
    parser.add_argument("--ci-matrix", action="store_true", help="read the planned GitHub matrix from stdin")
    args = parser.parse_args(argv)
    if args.ci_matrix and args.revisions:
        parser.error("укажи либо матрицу CI, либо ревизии")
    try:
        revisions = planned_revisions(sys.stdin) if args.ci_matrix else args.revisions or ["HEAD"]
        if inspect(revisions):
            return 1
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Не удалось проверить артефакты: {error}", file=sys.stderr)
        return 2
    print(f"Проверено деревьев Git: {len(revisions)}. Локальные базы, кэши и результаты сборки не найдены.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
