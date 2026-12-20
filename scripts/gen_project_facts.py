#!/usr/bin/env python3
"""Считает факты проекта для README и ТЗ (книга улучшений, п. 9.1).

Числа тестов, модулей, файлов и строк устаревают вручную; скрипт считает их по
репозиторию и сверяет с ними README.md и TECHNICAL_SPECIFICATION.md.

  python3 scripts/gen_project_facts.py            # напечатать факты
  python3 scripts/gen_project_facts.py --write    # обновить docs/project-facts.json и README
  python3 scripts/gen_project_facts.py --check    # страж: упасть при расхождении

`--check` не нужен Swift: он сравнивает docs/project-facts.json с кодом
(модули и версии — точно, счётчики — ±5%, как ProjectFactsTests) и проверяет,
что README/ТЗ называют текущие swift-tools-version, минимальную macOS и число
таргетов, не обещают режим Swift 6 и ссылаются только на существующие скрипты
и документы, а scripts/run-tests-only.sh гоняет все автоматические тестовые цели.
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
DOCS = ("README.md", "TECHNICAL_SPECIFICATION.md")
MANUAL_TEST_TARGET = "myCoderManualTests"
COUNTERS = ("sourceFiles", "sourceLines", "testAttributes", "testSuites")
EXACT = ("modules", "swiftToolsVersion", "minimumMacOS", "swiftLanguageMode",
         "automaticTestTargets", "strictConcurrencyTargets")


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


def target_blocks(text):
    """Пары (вид, имя, текст объявления) для каждого таргета Package.swift."""
    pattern = re.compile(r'\.(target|executableTarget|testTarget)\(\s*name:\s*"([^"]+)"')
    found = list(pattern.finditer(text))
    blocks = []
    for index, match in enumerate(found):
        end = found[index + 1].start() if index + 1 < len(found) else len(text)
        blocks.append((match.group(1), match.group(2), text[match.start():end]))
    return blocks


def package_facts(text):
    tools = re.search(r"swift-tools-version:\s*([0-9.]+)", text)
    macos = re.search(r'\.macOS\("([0-9.]+)"\)', text) or re.search(r"\.macOS\(\.v([0-9_]+)\)", text)
    language = re.search(r"swiftLanguage(?:Modes|Versions):\s*\[([^\]]*)\]", text)
    blocks = target_blocks(text)
    return {
        "modules": sorted({name for _, name, _ in blocks}),
        "swiftToolsVersion": tools.group(1) if tools else None,
        "minimumMacOS": macos.group(1).replace("_", ".") if macos else None,
        # None = пакетный режим языка по умолчанию для swift-tools-version (Swift 5).
        "swiftLanguageMode": language.group(1).strip() if language else None,
        "automaticTestTargets": sorted(name for kind, name, _ in blocks
                                       if kind == "testTarget" and name != MANUAL_TEST_TARGET),
        "strictConcurrencyTargets": sorted(name for _, name, body in blocks
                                           if "-strict-concurrency=complete" in body),
    }


def compute():
    tests = sum(p.read_text().count("@Test") for p in test_files())
    suites = sum(p.read_text().count("@Suite") for p in test_files())
    sources = source_files()
    facts = {"generatedAt": date.today().isoformat()}
    facts.update(package_facts(PACKAGE.read_text()))
    facts.update({
        "sourceFiles": len(sources),
        "sourceLines": sum(len(p.read_text().splitlines()) for p in sources),
        "testAttributes": tests,
        "testSuites": suites,
    })
    return facts


def within_five_percent(live, stored):
    if not stored:
        return live == 0
    return abs(live - stored) <= stored // 20


def compare_facts(live, stored):
    problems = []
    for key in EXACT:
        if live.get(key) != stored.get(key):
            problems.append(f"{key}: в коде {live.get(key)!r}, в {FACTS.name} {stored.get(key)!r}")
    for key in COUNTERS:
        if not within_five_percent(live[key], stored.get(key, 0)):
            problems.append(f"{key}: в коде {live[key]}, в {FACTS.name} {stored.get(key)} (больше ±5%)")
    return problems


SUMMARY = "<!-- project-facts -->"


def readme_summary(facts):
    return (f"{SUMMARY} {len(facts['modules'])} SwiftPM targets · "
            f"{facts['sourceFiles']:,} Swift source files · {facts['sourceLines']:,} source lines · "
            f"{facts['testAttributes']:,} `@Test` and {facts['testSuites']:,} `@Suite` occurrences")


def refresh_summary(text, facts):
    """Меняем только отмеченную строку. Пропавшая или дублированная метка требует проверки."""
    updated, count = re.subn(r"^" + re.escape(SUMMARY) + r".*$", readme_summary(facts), text, flags=re.M)
    if count != 1:
        raise ValueError(f"README.md должен содержать одну строку {SUMMARY}")
    return updated


def referenced_paths(text):
    """Пути scripts/…, docs/… и ./build-app.sh, которые документ называет."""
    paths = set(re.findall(r"(?:(?<=\./)|(?<![\w/.-]))((?:scripts|docs)/[\w./-]*[\w/])", text))
    if "./build-app.sh" in text:
        paths.add("build-app.sh")
    return sorted(paths)


def claims_swift6_mode(text):
    """Утверждение «режим Swift 6», не за которым следует отрицание."""
    for match in re.finditer(r"Swift[- ]6 (?:language )?mode|режим(?:е)? (?:языка )?Swift 6", text, re.I):
        tail = text[match.end():match.end() + 30]
        if not re.match(r"[^.;\n]*?\b(?:is not|not|isn't|не)\b", tail):
            return True
    return False


def check_document(name, text, facts, exists):
    problems = []
    tools = facts["swiftToolsVersion"]
    if f"swift-tools-version: {tools}" not in text:
        problems.append(f"{name}: не указан swift-tools-version: {tools}")
    macos_major = (facts["minimumMacOS"] or "").split(".")[0]
    if not re.search(rf"macOS(?:%20|\s)+{macos_major}\b", text):
        problems.append(f"{name}: не указана минимальная macOS {macos_major}")
    if facts["swiftLanguageMode"] is None and claims_swift6_mode(text):
        problems.append(f"{name}: заявлен режим языка Swift 6, а Package.swift его не включает")
    for path in referenced_paths(text):
        if not exists(path):
            problems.append(f"{name}: ссылка на несуществующий {path}")
    return problems


def check_target_count(text, facts):
    claimed = re.findall(r"(\d+) таргет", text)
    count = len(facts["modules"])
    return [f"TECHNICAL_SPECIFICATION.md: «{n} таргетов», а в Package.swift {count}"
            for n in claimed if int(n) != count]


def check_test_runner(text, facts):
    """run-tests-only.sh должен гонять ровно автоматические тестовые цели."""
    match = re.search(r"AUTOMATIC_TARGETS='([^']*)'", text)
    listed = sorted(match.group(1).split("|")) if match else []
    if listed != facts["automaticTestTargets"]:
        return [f"scripts/run-tests-only.sh: AUTOMATIC_TARGETS {listed}, "
                f"а автоматические цели Package.swift {facts['automaticTestTargets']}"]
    return []


def check():
    live = compute()
    if not FACTS.exists():
        return [f"нет {FACTS.relative_to(ROOT)}: запусти --write"]
    stored = json.loads(FACTS.read_text())
    problems = compare_facts(live, stored)

    def exists(path):
        return (ROOT / path.rstrip("/")).exists()

    for name in DOCS:
        text = (ROOT / name).read_text()
        problems += check_document(name, text, live, exists)
        if name == "README.md" and not problems:
            if text.count(SUMMARY) != 1 or readme_summary(stored) not in text.splitlines():
                problems.append("README.md: обнови строку статистики из docs/project-facts.json")
        if name == "TECHNICAL_SPECIFICATION.md":
            problems += check_target_count(text, live)
    problems += check_test_runner((ROOT / "scripts" / "run-tests-only.sh").read_text(), live)
    return problems


def main():
    if "--check" in sys.argv:
        problems = check()
        for problem in problems:
            print(f"✗ {problem}")
        if problems:
            print("Перегенерируй факты (--write) и поправь README/ТЗ.")
            return 1
        print("✓ README, ТЗ и docs/project-facts.json совпадают с кодом")
        return 0
    facts = compute()
    text = json.dumps(facts, indent=2, ensure_ascii=False) + "\n"
    if "--write" in sys.argv:
        readme = ROOT / "README.md"
        updated = refresh_summary(readme.read_text(), facts)
        FACTS.write_text(text)
        readme.write_text(updated)
        print(f"written {FACTS.relative_to(ROOT)} and {readme.name}")
    print(text, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
