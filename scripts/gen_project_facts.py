#!/usr/bin/env python3
"""Считает факты проекта для README и ТЗ (книга улучшений, п. 9.1).

Числа тестов, модулей, файлов и строк устаревают вручную; скрипт считает их по
репозиторию. Запись: python3 scripts/gen_project_facts.py --write
Проверка в тестах (ProjectFactsTests) падает, если docs/project-facts.json
разошёлся с кодом: перегенерируй его и обнови README/ТЗ.
"""
import json
import os
import re
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "myCoder" / "Sources"
PACKAGE = ROOT / "Package.swift"
FACTS = ROOT / "docs" / "project-facts.json"

def test_files():
    test_root = ROOT / "myCoder"
    files = []
    for directory, children, filenames in os.walk(test_root):
        children[:] = [name for name in children if name != ".build"]
        folder = Path(directory)
        if any(part.endswith("Tests") for part in folder.relative_to(test_root).parts):
            files.extend(folder / name for name in filenames if name.endswith(".swift"))
    return files

def source_files():
    return sorted(SOURCES.rglob("*.swift"))

def modules():
    text = PACKAGE.read_text()
    return sorted(set(re.findall(r'\.(?:target|executableTarget|testTarget)\(\s*name:\s*"([^"]+)"', text)))

def compute():
    tests = sum(p.read_text().count("@Test") for p in test_files())
    suites = sum(p.read_text().count("@Suite") for p in test_files())
    sources = source_files()
    return {
        "generatedAt": date.today().isoformat(),
        "modules": modules(),
        "sourceFiles": len(sources),
        "sourceLines": sum(len(p.read_text().splitlines()) for p in sources),
        "testAttributes": tests,
        "testSuites": suites,
    }

def main():
    facts = compute()
    text = json.dumps(facts, indent=2, ensure_ascii=False) + "\n"
    if "--write" in sys.argv:
        FACTS.write_text(text)
        print(f"written {FACTS.relative_to(ROOT)}")
    print(text, end="")

if __name__ == "__main__":
    main()
