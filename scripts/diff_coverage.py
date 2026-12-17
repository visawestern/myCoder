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
    - What: учитывает только добавленные строки (+), номера считает по @@."""
    result = {}
    current = None
    new_line = 0
    for line in diff_text.splitlines():
        if line.startswith("+++ b/"):
            current = line[6:].strip()
            result.setdefault(current, set())
        elif line.startswith("+++ ") or line.startswith("--- "):
            continue
        elif line.startswith("@@"):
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
    coverage = {relative(path, root): lines for path, lines in coverage.items()}
    rows = []
    total_executable = total_hit = 0
    for path, lines in sorted(changed.items()):
        if not path.endswith(".swift"):
            continue
        covered = coverage.get(path)
        if not covered:
            continue
        executable = [number for number in sorted(lines) if number in covered]
        if not executable:
            continue
        hit = [number for number in executable if covered[number] > 0]
        total_executable += len(executable)
        total_hit += len(hit)
        rows.append((path, len(hit), len(executable), [n for n in executable if n not in hit]))
    overall = 100.0 * total_hit / total_executable if total_executable else 100.0
    return rows, overall, overall >= threshold


def render(rows, overall, threshold):
    """- Input: строки отчёта, общий процент, порог.
    - Output: текст для CI.
    - What: по файлу показывает покрытие и непокрытые строки."""
    lines = [f"diff-coverage: {overall:.1f}% изменённых строк (порог {threshold:.0f}%)"]
    for path, hit, total, missed in rows:
        percent = 100.0 * hit / total
        lines.append(f"  {path}: {hit}/{total} ({percent:.0f}%)")
        if missed:
            lines.append("    без покрытия: " + ", ".join(str(n) for n in missed[:20])
                         + (" …" if len(missed) > 20 else ""))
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
    print("diff_coverage selftest: ok")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lcov")
    parser.add_argument("--diff")
    parser.add_argument("--root", default=".")
    parser.add_argument("--threshold", type=float, default=95.0)
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        selftest()
        return 0
    if not args.lcov or not args.diff:
        parser.error("нужны --lcov и --diff (или --selftest)")
    coverage = parse_lcov(Path(args.lcov).read_text(errors="ignore"))
    changed = changed_lines(Path(args.diff).read_text(errors="ignore"))
    rows, overall, passed = report(coverage, changed, args.root, args.threshold)
    print(render(rows, overall, args.threshold))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
