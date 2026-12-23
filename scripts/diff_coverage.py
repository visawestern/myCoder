#!/usr/bin/env python3
"""Покрытие ИЗМЕНЁННЫХ строк (книга улучшений, п. 6.5).

Правило «≥ 95% строк изменённого кода покрыты» проверяется этим скриптом:
он сопоставляет lcov-отчёт покрытия с unified diff и считает, какие
изменённые исполняемые строки реально прогонялись тестами.

Запуск:
  python3 scripts/diff_coverage.py --lcov coverage.lcov --diff change.diff \\
      --root . --threshold 95
  python3 scripts/diff_coverage.py --selftest

Код выхода 1, если покрытие изменённых строк ниже порога; 2 — если нет достоверного отчёта.
"""
import argparse
from functools import lru_cache
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryFile


def parse_lcov(text, *, is_measured_path=None, verify_measured_path=None):
    """- Input: lcov из `llvm-cov export -format=lcov`, необязательная проверка пути.
    - Output: {файл: {строка: попаданий}}.
    - What: читает DA-записи только из завершённых записей файлов."""
    files = {}
    current = None
    executable = {}
    totals = {}
    # LCOV uses LF (or CRLF) record delimiters. Unicode separators in
    # a source path are part of that path, not the start of a new record.
    for position, line in enumerate(text.replace("\r\n", "\n").split("\n"), 1):
        if line.startswith("SF:"):
            if current is not None:
                raise ValueError(f"строка {position}: предыдущая запись SF не завершена")
            current = line[3:].strip()
            if not current:
                raise ValueError(f"строка {position}: пустое имя файла SF")
            if current in files:
                raise ValueError(f"строка {position}: повторная запись SF")
            executable, totals = {}, {}
        elif line == "end_of_record":
            if current is None:
                raise ValueError(f"строка {position}: конец записи без SF")
            # LLVM includes LF/LH. Older reduced reports may omit them; when
            # present, they catch missing lines even after end_of_record.
            if not executable and "LF" not in totals:
                raise ValueError(f"строка {position}: нет записей DA или итога LF")
            actual_totals = {
                "LF": len(executable),
                "LH": sum(hits > 0 for hits in executable.values()),
            }
            mismatch = next((field for field, count in totals.items()
                             if actual_totals[field] != count), None)
            if mismatch is not None:
                if (is_measured_path is None or not summary_can_overcount(totals, actual_totals)
                        or (is_measured_path(current) and
                            (verify_measured_path is None or not verify_measured_path(current, executable)))):
                    raise ValueError(f"строка {position}: итог {mismatch} не совпадает с DA")
            files[current] = executable
            current = None
        elif line.startswith(("DA:", "LF:", "LH:")):
            if current is None:
                raise ValueError(f"строка {position}: данные покрытия без SF")
            field, value = line.split(":", 1)
            if field == "DA":
                numbers = value.split(",")[:2]
                if len(numbers) != 2 or not all(re.fullmatch(r"[0-9]+", item.strip()) for item in numbers):
                    raise ValueError(f"строка {position}: некорректная запись DA")
                number, hits = map(int, numbers)
                if number <= 0 or number in executable:
                    raise ValueError(f"строка {position}: недопустимый или повторный номер DA")
                executable[number] = hits
            else:
                if field in totals or not re.fullmatch(r"[0-9]+", value.strip()):
                    raise ValueError(f"строка {position}: некорректный итог {field}")
                totals[field] = int(value)
    if current is not None:
        raise ValueError("последняя запись SF не завершена")
    if not files:
        raise ValueError("нет ни одной завершённой записи SF")
    return files


def summary_can_overcount(totals, actual):
    """- Input: LLVM file summary and counts from complete per-line records.
    - Output: whether a nonempty record has a plausible additive summary.
    - What: LLVM emits DA from merged file coverage and LF/LH from function
      summaries. A mismatch on the diff still needs independent line evidence.
    - Dependencies: нет.
    """
    if not actual["LF"] or "LF" not in totals or "LH" not in totals:
        return False
    extra_lines = totals["LF"] - actual["LF"]
    extra_hits = totals["LH"] - actual["LH"]
    return 0 <= extra_hits <= extra_lines


_LLVM_ROW = re.compile(r"^ *([1-9][0-9]*)\| *([^ |]*) *\|(.*)$")
_LLVM_COUNT = re.compile(r"(?:[0-9]+|[0-9]+(?:\.[0-9]+)?[kKMGTPEZY])")
_MAX_SWIFT_SOURCE_BYTES = 1024 * 1024
_MAX_LLVM_VIEW_BYTES = 2 * 1024 * 1024


def llvm_view_line_counts(view, source):
    """Parse a single-file LLVM view only if it shows the exact source, once and in order."""
    # LLVM renders LF-delimited physical lines; Unicode separators inside
    # a source line must remain part of its exact text.
    physical = source.replace("\r\n", "\n").split("\n")
    if physical[-1] == "":
        physical.pop()  # No extra numbered row for the terminal LF.
    rendered = view.replace("\r\n", "\n").rstrip("\n").split("\n")
    if not physical or len(rendered) != len(physical):
        return None
    counts = {}
    for number, (line, original) in enumerate(zip(rendered, physical), 1):
        fields = _LLVM_ROW.fullmatch(line)
        if fields is None or fields[1] != str(number) or fields[3] != original:
            return None
        raw = fields[2]
        if raw:
            if not _LLVM_COUNT.fullmatch(raw):
                return None
            # LLVM abbreviates large counts. For those, it is only the
            # nonzero bit, not its printed magnitude, that is lossless.
            counts[number] = float(raw[:-1]) > 0 if raw[-1].isalpha() else int(raw)
    return counts


def native_line_verifier(root, binary, profile):
    """Build a fail-closed secondary check using the export's same binary and profile."""
    root = Path(root).resolve()

    @lru_cache(maxsize=16)
    def load(path):
        try:
            path = (root / path).resolve(strict=True)
            path.relative_to(root)
            with path.open("rb") as original:
                source = original.read(_MAX_SWIFT_SOURCE_BYTES + 1)
            if len(source) > _MAX_SWIFT_SOURCE_BYTES:
                return None
            args = ["xcrun", "llvm-cov", "show", str(binary), "-instr-profile", str(profile),
                    "--format=text", "--color=false", "--show-line-counts", "--show-regions=false",
                    "--show-expansions=false", "--show-instantiations=false", "--sources", str(path)]
            with TemporaryFile() as output:
                subprocess.run(args, cwd=root, check=True, timeout=15,
                               stdout=output, stderr=subprocess.DEVNULL)
                output.seek(0)
                view = output.read(_MAX_LLVM_VIEW_BYTES + 1)
            if len(view) > _MAX_LLVM_VIEW_BYTES:
                return None
            return llvm_view_line_counts(view.decode("utf-8"), source.decode("utf-8"))
        except (OSError, ValueError, subprocess.SubprocessError):
            return None

    def verify(path, executable):
        counts = load(path)
        return (counts is not None and counts.keys() == executable.keys()
                and all(count == (executable[line] > 0 if type(count) is bool else executable[line])
                        for line, count in counts.items()))

    return verify


_MAX_LLVM_SUMMARY_BYTES = 16 * 1024 * 1024


def native_missing_instrumented_paths(root, binary, profile, missing):
    """Cross-check missing SF records once against the same native coverage map.

    A truly uninstrumented path may be absent in both formats. An instrumented
    path omitted from LCOV is not evidence of 100% coverage.
    """
    args = ["xcrun", "llvm-cov", "export", "-instr-profile", str(profile),
            str(binary), "-format=text", "-summary-only"]
    try:
        with TemporaryFile() as output:
            subprocess.run(args, cwd=root, check=True, timeout=30,
                           stdout=output, stderr=subprocess.DEVNULL)
            output.seek(0)
            raw = output.read(_MAX_LLVM_SUMMARY_BYTES + 1)
        if len(raw) > _MAX_LLVM_SUMMARY_BYTES:
            raise ValueError("native summary is too large")
        summary = json.loads(raw)
        if summary["type"] != "llvm.coverage.json.export":
            raise ValueError("unexpected native report type")
        entry, = summary["data"]
        files = entry["files"]
        if not isinstance(files, list) or not files:
            raise ValueError("empty file list")
        candidates = set(missing)
        instrumented = set()
        for file in files:
            path = relative(file["filename"], root)
            count = file["summary"]["lines"]["count"]
            if type(count) is not int or count < 0:
                raise ValueError("invalid line count")
            if path in candidates and count > 0:
                instrumented.add(path)
        return sorted(instrumented)
    except (OSError, TypeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        raise ValueError("не удалось сверить отсутствующие записи с итогами LLVM") from error


_HUNK_HEADER = re.compile(r"^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?:.*)$")
_QUOTED_PATH = re.compile(r'^"((?:[^"\\]|\\.)*)"(?:\t.*)?$')
_PATH_ESCAPE = re.compile(r"(\\(?:[0-3][0-7]{2}|.))")
_PATH_CONTROL = dict(zip('abfnrtv\\"', b'\a\b\f\n\r\t\v\\"'))


def diff_target_path(raw):
    """- Input: Git destination header without the leading +++ marker.
    - Output: Git path relative to b/, or None for a deleted file.
    - What: decodes C-quoted byte escapes without stripping filename spaces."""
    if raw.startswith('"'):
        match = _QUOTED_PATH.fullmatch(raw)
        if not match:
            raise ValueError(f"Invalid Git diff destination: {raw}")
        decoded = bytearray()
        for index, part in enumerate(_PATH_ESCAPE.split(match[1])):
            if index % 2 == 0:
                decoded.extend(part.encode("utf-8"))
            elif len(part) == 4:
                decoded.append(int(part[1:], 8))
            elif part[1:] in _PATH_CONTROL:
                decoded.append(_PATH_CONTROL[part[1:]])
            else:
                raise ValueError(f"Invalid Git path escape: {part}")
        path = decoded.decode("utf-8", errors="surrogateescape")
    else:
        # Git separates a literal filename containing spaces from any metadata by TAB.
        path = raw.partition("\t")[0]
    if path == "/dev/null":
        return None
    if not path.startswith("b/") or len(path) == 2:
        raise ValueError("Git diff destination needs the b/ prefix (or /dev/null)")
    return path[2:]


def changed_lines(diff_text, *, canonical=False):
    """- Input: unified diff (git diff --unified=0).
    - Output: {path: {added line numbers}}.
    - What: tracks both hunk counts; only reads file headers outside hunks."""
    result = {}
    current = None
    has_destination = False
    new_line = old_left = new_left = 0
    # Unrelated Unicode line separators inside source text are not diff records.
    # A skip decision must not turn unknown patch output into zero additions.
    metadata = ("--- ", "index ", "old mode ", "new mode ", "deleted file mode ",
                "new file mode ", "similarity index ", "dissimilarity index ",
                "rename from ", "rename to ", "copy from ", "copy to ")
    for line in diff_text.split("\n"):
        if line.startswith("\\ "):
            continue  # Git's no-newline marker has no source line number.
        if old_left or new_left:
            marker = line[:1]
            if marker in (" ", "-"):
                old_left -= 1
            if marker in (" ", "+"):
                if marker == "+" and current is not None:
                    result.setdefault(current, set()).add(new_line)
                new_line += 1
                new_left -= 1
            if marker not in (" ", "+", "-") or min(old_left, new_left) < 0:
                raise ValueError("Unexpected data inside Git diff hunk")
        elif line.startswith("diff --git "):
            current = None
            has_destination = False
        elif line.startswith("+++ "):
            current = diff_target_path(line[4:])
            has_destination = True
        elif line.startswith("@@ "):
            if not has_destination:
                raise ValueError("Git diff hunk has no destination header")
            match = _HUNK_HEADER.fullmatch(line)
            if not match:
                raise ValueError("Invalid Git diff hunk header")
            old_left = int(match[1] or 1)
            new_line = int(match[2])
            new_left = int(match[3] or 1)
            if current is None and new_left:
                raise ValueError("Deleted Git diff destination has new lines")
        elif canonical and line and not line.startswith(metadata):
            raise ValueError("Unexpected metadata in canonical Git diff")
    if old_left or new_left:
        raise ValueError("Incomplete Git diff hunk")
    return result


def relative(path, root):
    """- Input: абсолютный путь и корень репозитория.
    - Output: путь относительно корня (или исходный).
    - What: lcov пишет абсолютные SF-пути, diff — относительные."""
    try:
        base = Path(root).resolve()
        return str((base / path).resolve().relative_to(base))
    except (ValueError, OSError):
        return path


def report(coverage, changed, root, threshold=95.0):
    """- Input: покрытие, изменённые строки, корень, порог.
    - Output: (строки отчёта, общий процент, пройдено ли).
    - What: считает исполняемые изменённые строки и покрытые (hits > 0)."""
    rows, _ = report_with_missing(coverage, changed, root)
    return summarize(rows, threshold)


def summarize(rows, threshold):
    """Aggregate executable line counts once for both CI and direct callers."""
    total_executable = sum(total for _, _, total, _ in rows)
    total_hit = sum(hit for _, hit, _, _ in rows)
    overall = 100.0 * total_hit / total_executable if total_executable else 100.0
    return rows, overall, overall >= threshold


def report_with_missing(coverage, changed, root):
    """- Input: покрытие, изменённые строки, корень.
    - Output: (строки отчёта, изменённые Swift-файлы без данных покрытия).
    - What: называет отсутствующие в LCOV файлы. Пустая запись SF —
      отдельный случай: отчёт явно не указывает ни одной исполняемой строки."""
    by_path = {}
    for source, lines in coverage.items():
        path = relative(source, root)
        if path in by_path:
            raise ValueError(f"несколько записей SF для одного файла: {path}")
        by_path[path] = lines
    rows = []
    missing = []
    for path, lines in sorted(changed.items()):
        if not path.endswith(".swift"):
            continue
        covered = by_path.get(path)
        if covered is None:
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
        lines.append(f"  {path}: нет данных покрытия в LCOV")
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
@@ -1 +1,3 @@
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
    rows2, missing = report_with_missing(parse_lcov("SF:/repo/c.swift\nDA:2,1\nDA:3,1\nend_of_record\n"), parsed, "/repo")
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
    parser.add_argument("--llvm-binary", help="тот же бинарник, что использовал llvm-cov export")
    parser.add_argument("--llvm-profile", help="тот же profdata, что использовал llvm-cov export")
    parser.add_argument("--threshold", type=float, default=95.0)
    parser.add_argument("--selftest", action="store_true")
    parser.add_argument("--count-added-lines", action="store_true")
    args = parser.parse_args(argv)
    if args.selftest:
        selftest()
        return 0
    if not args.diff or (not args.count_added_lines and not args.lcov):
        parser.error("нужны --diff и --lcov (или --count-added-lines / --selftest)")
    try:
        with Path(args.diff).open(encoding="utf-8", errors="surrogateescape", newline="") as diff:
            changed = changed_lines(diff.read(), canonical=args.count_added_lines)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    if args.count_added_lines:
        print(sum(len(lines) for path, lines in changed.items() if path.endswith(".swift")))
        return 0
    measured = {path for path in changed if path.endswith(".swift")}
    if (args.llvm_binary is None) != (args.llvm_profile is None):
        parser.error("--llvm-binary и --llvm-profile требуются вместе")
    verifier = (native_line_verifier(args.root, args.llvm_binary, args.llvm_profile)
                if args.llvm_binary is not None else None)
    try:
        coverage = parse_lcov(
            Path(args.lcov).read_text(encoding="utf-8"),
            is_measured_path=lambda source: relative(source, args.root) in measured,
            verify_measured_path=verifier,
        )
        rows, missing = report_with_missing(coverage, changed, args.root)
        if missing and args.llvm_binary is not None:
            dropped = native_missing_instrumented_paths(
                args.root, args.llvm_binary, args.llvm_profile, missing,
            )
            if dropped:
                raise ValueError("нет записей SF для инструментированных файлов: "
                                 + ", ".join(dropped))
    except (OSError, UnicodeError) as error:
        parser.error(f"не удалось прочитать отчёт LCOV ({type(error).__name__})")
    except ValueError as error:
        parser.error(f"некорректный отчёт LCOV: {error}")
    rows, overall, passed = summarize(rows, args.threshold)
    print(render(rows, overall, args.threshold, missing))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
