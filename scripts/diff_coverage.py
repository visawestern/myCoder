#!/usr/bin/env python3
"""Покрытие ИЗМЕНЁННЫХ строк (книга улучшений, п. 6.5).

Правило «≥ 95% строк изменённого кода покрыты» проверяется этим скриптом:
он сопоставляет lcov-отчёт покрытия с unified diff и считает, какие
изменённые исполняемые строки реально прогонялись тестами.

Запуск:
  python3 scripts/diff_coverage.py --lcov coverage.lcov --diff change.diff \\
      --root . --threshold 95
  python3 scripts/diff_coverage.py --selftest

Код выхода 1, если покрытие изменённых строк ниже порога.
"""
import argparse
import re
import sys
from pathlib import Path


def parse_lcov(text):
    """- Input: lcov из `llvm-cov export -format=lcov`.
    - Output: {файл: {строка: попаданий}}.
    - What: читает только DA-записи (исполняемые строки)."""
    files = {}
    current = None
    for line in text.splitlines():
        if line.startswith("SF:"):
            current = line[3:].strip()
            files.setdefault(current, {})
        elif line.startswith("DA:") and current:
            number, hits = line[3:].split(",")[:2]
            files[current][int(number)] = int(float(hits))
    return files


def changed_lines(diff_text):
    """- Input: unified diff (`git diff --unified=0`).
    - Output: {путь: {номера новых строк}}.
    - What: учитывает только добавленные строки (+), номера считает по @@.
      Заголовки `---`/`+++` распознаются только между `diff --git` и первым
      `@@`, поэтому добавленная строка с текстом «++…» не теряется."""
    result = {}
    current = None
    in_header = False
    new_line = 0
    for line in diff_text.splitlines():
        if line.startswith("diff --git "):
            current = None
            in_header = True
        elif in_header and line.startswith("+++ "):
            target = line[4:].strip()
            current = target[2:] if target.startswith("b/") else None
            if current is not None:
                result.setdefault(current, set())
        elif in_header and not line.startswith("@@"):
            continue  # ---, index, new file mode, rename …
        elif line.startswith("@@"):
            in_header = False
            match = re.search(r"\+(\d+)(?:,(\d+))?", line)
            if match:
                new_line = int(match.group(1))
        elif current is None:
            continue
        elif line.startswith("+"):
            result[current].add(new_line)
            new_line += 1
        elif line.startswith(" "):
            new_line += 1
        # удалённые строки не двигают счётчик новых
    return {path: lines for path, lines in result.items() if lines}


def relative(path, root):
    """- Input: абсолютный путь и корень репозитория.
    - Output: путь относительно корня (или исходный).
    - What: lcov пишет абсолютные SF-пути, diff — относительные."""
    try:
        return str(Path(path).resolve().relative_to(Path(root).resolve()))
    except (ValueError, OSError):
        return path


def report(coverage, changed, root, threshold=95.0):
    """- Input: покрытие, изменённые строки, корень, порог.
    - Output: (строки отчёта, общий процент, пройдено ли).
    - What: считает исполняемые изменённые строки и покрытые (hits > 0)."""
    rows, _ = report_with_missing(coverage, changed, root)
    total_executable = sum(total for _, _, total, _ in rows)
    total_hit = sum(hit for _, hit, _, _ in rows)
    overall = 100.0 * total_hit / total_executable if total_executable else 100.0
    return rows, overall, overall >= threshold


def report_with_missing(coverage, changed, root):
    """- Input: покрытие, изменённые строки, корень.
    - Output: (строки отчёта, изменённые Swift-файлы без данных покрытия).
    - What: файл, которого нет в lcov (исполняемый таргет, линтер), не
      влияет на процент, но называется в отчёте, а не пропадает молча."""
    coverage = {relative(path, root): lines for path, lines in coverage.items()}
    rows = []
    missing = []
    for path, lines in sorted(changed.items()):
        if not path.endswith(".swift"):
            continue
        covered = coverage.get(path)
        if not covered:
            missing.append(path)
            continue
        executable = [number for number in sorted(lines) if number in covered]
        if not executable:
            continue
        hit = [number for number in executable if covered[number] > 0]
        rows.append((path, len(hit), len(executable), [n for n in executable if n not in hit]))
    return rows, missing


def render(rows, overall, threshold, missing=()):
    """- Input: строки отчёта, общий процент, порог, файлы без покрытия.
    - Output: текст для CI.
    - What: по файлу показывает покрытие и непокрытые строки."""
    lines = [f"diff-coverage: {overall:.1f}% изменённых строк (порог {threshold:.0f}%)"]
    for path, hit, total, missed in rows:
        percent = 100.0 * hit / total
        lines.append(f"  {path}: {hit}/{total} ({percent:.0f}%)")
        if missed:
            lines.append("    без покрытия: " + ", ".join(str(n) for n in missed[:20])
                         + (" …" if len(missed) > 20 else ""))
    for path in missing:
        lines.append(f"  {path}: нет данных покрытия (файл не входит в тестовый бинарь)")
    return "\n".join(lines)


def selftest():
    """- Input: нет. - Output: нет, падает при ошибке.
    - What: встроенные проверки разбора и подсчёта на фикстурах."""
    lcov = """SF:/repo/a.swift
DA:1,1
DA:2,1
DA:3,0
DA:4,0
end_of_record
SF:/repo/b.swift
DA:10,2
end_of_record
"""
    diff = """diff --git a/a.swift b/a.swift
--- a/a.swift
+++ b/a.swift
@@ -0,0 +1,3 @@
-old
+new one
+new two
+unchanged
diff --git a/b.swift b/b.swift
--- a/b.swift
+++ b/b.swift
@@ -9,0 +10 @@
+changed
"""
    coverage = parse_lcov(lcov)
    changed = changed_lines(diff)
    assert changed["a.swift"] == {1, 2, 3}, changed
    assert changed["b.swift"] == {10}, changed
    rows, overall, passed = report(coverage, changed, "/repo", threshold=95)
    # a.swift: строки 1,2 покрыты, 3 нет; b.swift: 10 покрыта → 3/4 = 75%
    assert len(rows) == 2, rows
    assert abs(overall - 75.0) < 0.001, overall
    assert not passed
    _, overall_ok, passed_ok = report(coverage, {"a.swift": {1, 2}}, "/repo", threshold=95)
    assert overall_ok == 100.0 and passed_ok
    assert "без покрытия: 3" in render(rows, overall, 95), render(rows, overall, 95)
    # Добавленная строка с текстом «++ x» и удалённый файл не путают разбор.
    tricky = """diff --git a/c.swift b/c.swift
--- a/c.swift
+++ b/c.swift
@@ -1,0 +2,2 @@
+++ not a header
+-- not a header either
diff --git a/gone.swift b/gone.swift
deleted file mode 100644
--- a/gone.swift
+++ /dev/null
@@ -1 +0,0 @@
-let gone = 1
diff --git a/main.swift b/main.swift
--- a/main.swift
+++ b/main.swift
@@ -0,0 +1 @@
+let entry = 1
"""
    parsed = changed_lines(tricky)
    assert parsed == {"c.swift": {2, 3}, "main.swift": {1}}, parsed
    rows2, missing = report_with_missing(parse_lcov("SF:/repo/c.swift\nDA:2,1\nDA:3,1\n"), parsed, "/repo")
    assert missing == ["main.swift"], missing
    assert "main.swift: нет данных покрытия" in render(rows2, 100.0, 95, missing)
    print("diff_coverage selftest: ok")


def main(argv=None):
    """- Input: аргументы командной строки (None — из sys.argv).
    - Output: код выхода: 0 — порог пройден, 1 — нет.
    - What: читает lcov и diff, печатает отчёт с непокрытыми строками."""
    parser = argparse.ArgumentParser()
    parser.add_argument("--lcov")
    parser.add_argument("--diff")
    parser.add_argument("--root", default=".")
    parser.add_argument("--threshold", type=float, default=95.0)
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args(argv)
    if args.selftest:
        selftest()
        return 0
    if not args.lcov or not args.diff:
        parser.error("нужны --lcov и --diff (или --selftest)")
    coverage = parse_lcov(Path(args.lcov).read_text(errors="ignore"))
    changed = changed_lines(Path(args.diff).read_text(errors="ignore"))
    rows, overall, passed = report(coverage, changed, args.root, args.threshold)
    _, missing = report_with_missing(coverage, changed, args.root)
    print(render(rows, overall, args.threshold, missing))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
