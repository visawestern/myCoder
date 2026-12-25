#!/usr/bin/env python3
"""Считает факты проекта для README и ТЗ (книга улучшений, п. 9.1).

Числа тестов, модулей, файлов и строк устаревают вручную; скрипт считает их по
репозиторию и сверяет с ними README.md и TECHNICAL_SPECIFICATION.md.

  python3 scripts/gen_project_facts.py            # напечатать факты
  python3 scripts/gen_project_facts.py --write    # обновить JSON, README и граф в ТЗ
  python3 scripts/gen_project_facts.py --check    # страж: упасть при расхождении

`--check` не нужен Swift: он сравнивает docs/project-facts.json с кодом
(модули и версии — точно, счётчики — ±5%, как ProjectFactsTests) и проверяет,
что README/ТЗ называют текущие swift-tools-version и минимальную macOS,
архитектурная таблица ТЗ совпадает с манифестом, ссылки существуют, а
scripts/run-tests-only.sh гоняет все автоматические тестовые цели. Индекс
корня docs/ сверяется со списком отслеживаемых путей Git (п. 9.4).
"""
import json
import os
import posixpath
import re
import subprocess
import sys
from datetime import date
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "myCoder" / "Sources"
PACKAGE = ROOT / "Package.swift"
FACTS = ROOT / "docs" / "project-facts.json"
DOCS = ("README.md", "TECHNICAL_SPECIFICATION.md")
MANUAL_TEST_TARGET = "myCoderManualTests"
COUNTERS = ("sourceFiles", "sourceLines", "testAttributes", "testSuites")
EXACT = ("modules", "targetGraph", "swiftToolsVersion", "minimumMacOS", "swiftLanguageMode",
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


def default_package_body(text):
    """Ограничить граф исходным Package(...), не включая условные добавления целей."""
    package = re.search(r"\b(?:let|var)\s+package\s*=\s*Package\s*\(", text)
    if not package:
        return text
    depth = 1
    body = text[package.end():]
    # После удаления комментариев скобки внутри строк остаются неактивными.
    for token in re.finditer(r'"(?:\\.|[^"\\])*"|[()]', body):
        if token[0] == "(":
            depth += 1
        elif token[0] == ")":
            depth -= 1
            if depth == 0:
                return body[:token.start()]
    raise ValueError("Package.swift: незакрытое объявление Package(...)")


def target_blocks(text):
    """Пары (вид, имя, текст объявления) для целей обычной сборки Package.swift."""
    token = re.compile(r'"(?:\\.|[^"\\])*"|/\*.*?\*/|//[^\n]*', re.S)
    text = token.sub(lambda match: match.group() if match.group().startswith('"') else " ", text)
    text = default_package_body(text)
    pattern = re.compile(r'\.(target|executableTarget|testTarget)\(\s*name:\s*"([^"]+)"')
    found = list(pattern.finditer(text))
    blocks = []
    for index, match in enumerate(found):
        end = found[index + 1].start() if index + 1 < len(found) else len(text)
        blocks.append((match.group(1), match.group(2), text[match.start():end]))
    return blocks


def target_definition(kind, name, body):
    """Parse the manifest's explicit target paths and supported dependency spellings."""
    path = re.search(r'\bpath:\s*"([^"]+)"', body)
    dependency_list = re.search(r"\bdependencies\s*:\s*\[([^\]]*)\]", body)
    if not dependency_list and re.search(r"\bdependencies\s*:", body):
        raise ValueError(f"Package.swift: {name}: ожидался явный список зависимостей")
    entries = dependency_list.group(1) if dependency_list else ""
    item = re.compile(
        r'\s*(?:"([^"]+)"|\.(?:byName|target)\(\s*name:\s*"([^"]+)"\s*\)'
        r'|\.product\(\s*name:\s*"([^"]+)"\s*,\s*package:\s*"([^"]+)"\s*\))\s*(?:,|$)'
    )
    dependencies = []
    while entries.strip():
        match = item.match(entries)
        if not match:
            raise ValueError(f"Package.swift: {name}: неизвестная форма зависимости: {entries.strip()!r}")
        literal, local, product, package = match.groups()
        dependencies.append(literal or local or f"{product} ({package})")
        entries = entries[match.end():]
    default_path = f"{'Tests' if kind == 'testTarget' else 'Sources'}/{name}"
    return {"name": name, "kind": kind, "path": path.group(1) if path else default_path,
            "dependencies": dependencies}


def package_facts(text):
    tools = re.search(r"swift-tools-version:\s*([0-9.]+)", text)
    macos = re.search(r'\.macOS\("([0-9.]+)"\)', text) or re.search(r"\.macOS\(\.v([0-9_]+)\)", text)
    language = re.search(r"swiftLanguage(?:Modes|Versions):\s*\[([^\]]*)\]", text)
    blocks = target_blocks(text)
    shared_v6 = re.search(r"let\s+swift6OptInSettings[^=]*=\s*\[\s*\.swiftLanguageMode\(\.v6\)", text)
    def strict(body):
        return ("-strict-concurrency=complete" in body or ".swiftLanguageMode(.v6)" in body
                or (shared_v6 and re.search(r"swiftSettings:\s*swift6OptInSettings\b", body)))
    return {
        "modules": sorted({name for _, name, _ in blocks}),
        "targetGraph": [target_definition(kind, name, body) for kind, name, body in blocks],
        "swiftToolsVersion": tools.group(1) if tools else None,
        "minimumMacOS": macos.group(1).replace("_", ".") if macos else None,
        # None = пакетный режим языка по умолчанию для swift-tools-version (Swift 5).
        "swiftLanguageMode": language.group(1).strip() if language else None,
        "automaticTestTargets": sorted(name for kind, name, _ in blocks
                                       if kind == "testTarget" and name != MANUAL_TEST_TARGET),
        "strictConcurrencyTargets": sorted(name for _, name, body in blocks
                                           if strict(body)),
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
            if key == "targetGraph":
                expected = {target["name"]: target for target in live[key]}
                actual = {target["name"]: target for target in stored.get(key, [])}
                changes = sorted(name for name in expected.keys() | actual.keys()
                                 if expected.get(name) != actual.get(name))
                detail = ", ".join(changes) or "порядок целей"
                problems.append(f"{key}: в {FACTS.name} расходятся определения: {detail}")
                continue
            problems.append(f"{key}: в коде {live.get(key)!r}, в {FACTS.name} {stored.get(key)!r}")
    for key in COUNTERS:
        if not within_five_percent(live[key], stored.get(key, 0)):
            problems.append(f"{key}: в коде {live[key]}, в {FACTS.name} {stored.get(key)} (больше ±5%)")
    return problems


SUMMARY = "<!-- project-facts -->"
ARCH_START = "<!-- project-architecture:start -->"
ARCH_END = "<!-- project-architecture:end -->"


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


def architecture_table(facts):
    """Canonical architecture table in manifest order, not a second hand-maintained topology."""
    rows = [ARCH_START, "| Цель | Тип SwiftPM | Каталог | Прямые зависимости |", "|---|---|---|---|"]
    for target in facts["targetGraph"]:
        deps = ", ".join(f"`{dep}`" for dep in target["dependencies"]) or "—"
        rows.append(f"| `{target['name']}` | `{target['kind']}` | `{target['path']}` | {deps} |")
    return "\n".join(rows + [ARCH_END])


def refresh_architecture(text, facts):
    pattern = re.escape(ARCH_START) + r"\n.*?^" + re.escape(ARCH_END) + r"$"
    updated, count = re.subn("^" + pattern, lambda _: architecture_table(facts), text, flags=re.M | re.S)
    if count != 1 or text.count(ARCH_START) != 1 or text.count(ARCH_END) != 1:
        raise ValueError(f"TECHNICAL_SPECIFICATION.md: ожидается одна пара {ARCH_START} и {ARCH_END}")
    return updated


def check_architecture(text, facts):
    try:
        if refresh_architecture(text, facts) != text:
            return ["TECHNICAL_SPECIFICATION.md: граф целей или зависимостей не совпадает с Package.swift"]
    except ValueError as error:
        return [str(error)]
    return []


def referenced_paths(text):
    """Пути scripts/…, docs/…, vendor/… и ./build-app.sh, которые документ называет."""
    paths = set(re.findall(r"(?:(?<=\./)|(?<![\w/.-]))((?:scripts|docs|vendor)/[\w./-]*[\w/])", text))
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


def check_docs_index(root):
    """Check the index against tracked paths, without opening its link targets."""
    index = "docs/README.md"
    try:
        paths = subprocess.check_output(
            ["git", "-C", os.fspath(root), "ls-files", "-z", "--full-name"],
            stderr=subprocess.PIPE,
        )
    except (OSError, subprocess.CalledProcessError):
        return [f"{index}: не удалось получить список файлов Git"]
    tracked = {os.fsdecode(path) for path in paths.split(b"\0") if path}
    if index not in tracked:
        return [f"{index}: индекс не отслеживается Git"]
    path = root / index
    if path.is_symlink() or path.parent.is_symlink():
        return [f"{index}: индекс должен быть обычным файлом"]
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return [f"{index}: не удалось прочитать индекс"]

    # Use lexical order so examples inside comments, fences and same-line
    # code spans stay inert. A real link consumes its raw destination before
    # looking for the next span (a destination may itself contain backticks).
    inline_code = (r"(?<![\\`])(?:\\\\)*(?P<code_ticks>`+)(?!`)"
                   r"[^\n]*?(?<!`)(?P=code_ticks)(?!`)")
    token = re.compile(
        r"<!--.*?(?:-->|\Z)"
        r"|^ {0,3}(?P<backticks>`{3,})(?!`)[^`\n]*(?:\n|\Z)"
        r".*?(?:^ {0,3}(?P=backticks)`*[ \t]*(?:\n|\Z)|\Z)"
        r"|^ {0,3}(?P<tildes>~{3,})(?!~)[^\n]*(?:\n|\Z)"
        r".*?(?:^ {0,3}(?P=tildes)~*[ \t]*(?:\n|\Z)|\Z)"
        r"|" + inline_code + r"|\\[\\\[\]]"
        r"|(?P<link_start>!?\[)|(?P<link_end>\])|\n",
        re.MULTILINE | re.DOTALL,
    )
    destination_token = re.compile(r"\(([^()\s]+)\)")
    indexed = set()
    problems = []
    # Scan once through the simple inline-link grammar. An unescaped next
    # opener supersedes an unfinished label; code/escaped brackets are inert.
    offset = 0
    label = None
    while match := token.search(text, offset):
        offset = match.end()
        if match["link_start"] is not None:
            label = (offset, match["link_start"] == "![")
            continue
        if match["link_end"] is None:
            if "\n" in match[0]:
                label = None
            continue
        if label is None:
            continue
        label_start, is_image = label
        label = None
        if label_start == match.start():
            continue
        target_token = destination_token.match(text, offset)
        if target_token is None:
            continue
        offset = target_token.end()
        if is_image:
            continue
        destination = target_token[1]
        try:
            url = urlsplit(destination)
            path = unquote(url.path, errors="strict")
        except (UnicodeError, ValueError):
            problems.append(f"{index}: неверная ссылка: {destination}")
            continue
        if url.scheme or url.netloc or not path:
            continue
        target = posixpath.normpath(posixpath.join("docs", path))
        if target in tracked and not path.endswith("/"):
            indexed.add(target)
        elif not any(name.startswith(target + "/") for name in tracked):
            problems.append(f"{index}: цель ссылки не отслеживается: {destination}")

    direct_files = {name for name in tracked if name.startswith("docs/") and name.count("/") == 1}
    problems.extend(f"{index}: нет ссылки на {name}"
                    for name in sorted(direct_files - indexed - {index}))
    return problems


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
            problems += check_architecture(text, live)
    problems += check_test_runner((ROOT / "scripts" / "run-tests-only.sh").read_text(), live)
    problems += check_docs_index(ROOT)
    return problems


def main():
    if "--check" in sys.argv:
        problems = check()
        for problem in problems:
            print(f"✗ {problem}")
        if problems:
            print("Поправь документацию; при изменении фактов обнови их через --write.")
            return 1
        print("✓ README, ТЗ, индекс docs/ и факты проекта проверены")
        return 0
    facts = compute()
    text = json.dumps(facts, indent=2, ensure_ascii=False) + "\n"
    if "--write" in sys.argv:
        readme = ROOT / "README.md"
        spec = ROOT / "TECHNICAL_SPECIFICATION.md"
        updated = refresh_summary(readme.read_text(), facts)
        updated_spec = refresh_architecture(spec.read_text(), facts)
        FACTS.write_text(text)
        readme.write_text(updated)
        spec.write_text(updated_spec)
        print(f"written {FACTS.relative_to(ROOT)}, {readme.name} and {spec.name}")
    print(text, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
