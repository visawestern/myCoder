#!/usr/bin/env python3
"""Каркас контракта для функций файла без маркеров (книга улучшений, п. 9.3).

Печатает готовые шаблоны `/// - Input/Output/What/Dependencies` для каждой
функции, у которой контракт неполный: «What» и «Dependencies» остаётся
дописать руками, остальное подставляется из сигнатуры.

Использование:
  python3 scripts/contract_skeleton.py myCoder/Sources/Storage/File.swift
  python3 scripts/contract_skeleton.py myCoder/Sources/Storage/File.swift --limit 5
"""
import re
import sys
from pathlib import Path

MARKERS = ("- Input:", "- Output:", "- What:", "- Dependencies:")
FUNC = re.compile(
    r"^\s*(?:package |public |private |fileprivate |internal )?"
    r"(?:static |class |nonisolated |mutating )*func\s+([A-Za-z_][A-Za-z0-9_]*)\((.*)\)"
    r"\s*(?:async\s*)?(?:throws\s*)?(?:->\s*([^{]+))?\{?")


def split_parameters(_raw):
    """Режет список параметров по запятым верхнего уровня (скобки не в счёт)."""
    parts, depth, current = [], 0, ""
    for char in _raw:
        if char in "([{<": depth += 1
        elif char in ")]}>": depth = max(0, depth - 1)
        if char == "," and depth == 0:
            parts.append(current); current = ""
        else:
            current += char
    if current.strip(): parts.append(current)
    return [part.split(":")[0].strip() for part in parts if part.strip()]


def main():
    path = Path(sys.argv[1])
    limit = None
    if "--limit" in sys.argv:
        limit = int(sys.argv[sys.argv.index("--limit") + 1])
    lines = path.read_text().split("\n")
    found = 0
    for i, line in enumerate(lines):
        match = FUNC.match(line)
        if not match:
            continue
        doc = []
        j = i - 1
        while j >= 0 and lines[j].strip().startswith("///"):
            doc.append(lines[j])
            j -= 1
        if all(any(marker in entry for entry in doc) for marker in MARKERS):
            continue
        params = split_parameters(match.group(2))
        returns = (match.group(3) or "нет").strip()
        print(f"// {path}:{i + 1}")
        print(f"/// - Input: {', '.join(params) or 'нет'}")
        print(f"/// - Output: {returns}")
        print("/// - What: <что делает>")
        print("/// - Dependencies: <на что опирается>")
        print(f"func {match.group(1)} …")
        print()
        found += 1
        if limit is not None and found >= limit:
            break
    print(f"// функций без полного контракта: {found}")


if __name__ == "__main__":
    main()
