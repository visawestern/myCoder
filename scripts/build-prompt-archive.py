#!/usr/bin/env python3
"""Собирает снапшот архива промптов Claude Code в ресурс приложения.

Источник — публичный архив Piebald-AI/claude-code-system-prompts (MIT): из
выпусков Claude Code туда извлечены фрагменты его промптов (правила системы,
описания инструментов, промпты агентов, навыки, служебные напоминания).

Скрипт качает архив фиксированного коммита (или читает локальную копию),
разбирает служебный комментарий каждого файла и пишет в
myCoder/Sources/Resources/PromptArchive/:

  claude_code_prompt_archive.jsonl           один фрагмент на строку
  claude_code_prompt_archive_manifest.json   источник, коммит, лицензия,
                                             контрольные суммы, счётчики
  claude_code_prompt_archive_LICENSE.txt     текст лицензии MIT

SwiftPM раскладывает ресурсы каталога в корень бандла приложения, поэтому
имена файлов уникальны. Приложение сверяет SHA-256 архива с манифестом и
импортирует снапшот в базу ровно один раз.

Использование (из корня репозитория):
  python3 -I scripts/build-prompt-archive.py --commit <sha>
  python3 -I scripts/build-prompt-archive.py --commit <sha> --source-dir <каталог>

--source-dir — распакованный архив того же коммита (system-prompts/*.md и
LICENSE); тогда сеть не нужна. Выход можно перенаправить через --out.
"""
import argparse
import datetime
import hashlib
import json
import re
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path

SOURCE_URL = "https://github.com/Piebald-AI/claude-code-system-prompts"
ARCHIVE_URL = "https://codeload.github.com/Piebald-AI/claude-code-system-prompts/tar.gz/{commit}"
OUTPUT_DIR = Path(__file__).resolve().parents[1] / "myCoder" / "Sources" / "Resources" / "PromptArchive"
ARCHIVE_NAME = "claude_code_prompt_archive"
COMMIT_SHA = re.compile(r"[0-9a-f]{40}")
FRONT_MATTER = re.compile(r"\A<!--(.*?)-->", re.S)
FIELD = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)\s*:\s*"((?:[^"\\]|\\.)*)"', re.S)
REQUIRED_FIELDS = ("name", "description", "ccVersion")
# Порядок важен: более длинный префикс проверяется раньше короткого.
CATEGORIES = (
    "system-prompt", "system-reminder", "tool-description", "tool-parameter",
    "agent-prompt", "skill", "data",
)
# Потолки на случай повреждённого или подменённого архива.
MAX_MEMBER_BYTES = 2 * 1024 * 1024
MAX_TOTAL_BYTES = 32 * 1024 * 1024


def download(commit):
    """Качает tarball коммита в новый пустой временный каталог.

    :param commit: полный SHA коммита.
    :return: путь к скачанному tarball.
    """
    url = ARCHIVE_URL.format(commit=commit)
    request = urllib.request.Request(url, headers={"User-Agent": "myCoder-prompt-archive"})
    directory = Path(tempfile.mkdtemp(prefix="mycoder-prompt-archive-"))
    target = directory / "source.tar.gz"
    with urllib.request.urlopen(request, timeout=120) as response:
        target.write_bytes(response.read(MAX_TOTAL_BYTES + 1))
    if target.stat().st_size > MAX_TOTAL_BYTES:
        raise SystemExit(f"архив больше {MAX_TOTAL_BYTES} байт — подозрительно, прервано")
    return target


def read_tarball(archive_path):
    """Читает tarball в память, ничего не распаковывая на диск.

    :param archive_path: путь к tar.gz.
    :return: (словарь `имя файла -> байты` для system-prompts/*.md, текст LICENSE).
    """
    files = {}
    license_text = None
    total = 0
    with tarfile.open(archive_path, "r:gz") as tar:
        for member in tar:
            if not member.isfile():
                continue
            parts = Path(member.name).parts
            if not parts or any(part in ("..", "") or part.startswith("/") for part in parts):
                continue
            if member.size > MAX_MEMBER_BYTES:
                raise SystemExit(f"{member.name}: файл больше {MAX_MEMBER_BYTES} байт")
            handle = tar.extractfile(member)
            if handle is None:
                continue
            data = handle.read()
            total += len(data)
            if total > MAX_TOTAL_BYTES:
                raise SystemExit(f"архив больше {MAX_TOTAL_BYTES} байт — подозрительно, прервано")
            name = parts[-1]
            if len(parts) == 2 and name == "LICENSE":
                license_text = data.decode("utf-8")
            elif len(parts) == 3 and parts[1] == "system-prompts" and name.endswith(".md"):
                files[name] = data
    return files, license_text


def read_source_dir(source_dir):
    """Читает локальную распакованную копию архива.

    :param source_dir: каталог с system-prompts/ и LICENSE.
    :return: (словарь `имя файла -> байты`, текст LICENSE).
    """
    directory = Path(source_dir)
    license_path = directory / "LICENSE"
    license_text = license_path.read_text(encoding="utf-8") if license_path.is_file() else None
    files = {
        path.name: path.read_bytes()
        for path in sorted((directory / "system-prompts").glob("*.md"))
    }
    return files, license_text


def category_of(fragment_id):
    """Категория фрагмента по префиксу имени файла.

    :param fragment_id: имя файла без .md.
    :return: имя категории либо other для неизвестного префикса.
    """
    for category in CATEGORIES:
        if fragment_id.startswith(category + "-"):
            return category
    return "other"


def parse_fragment(file_name, raw):
    """Разбирает один файл архива.

    :param file_name: имя файла (с .md).
    :param raw: байты файла.
    :return: словарь-запись JSONL.
    """
    text = raw.decode("utf-8")
    match = FRONT_MATTER.match(text)
    if not match:
        raise SystemExit(f"{file_name}: нет служебного комментария в начале файла")
    fields = dict(FIELD.findall(match.group(1)))
    for key in REQUIRED_FIELDS:
        if key not in fields:
            raise SystemExit(f"{file_name}: в служебном комментарии нет поля {key}")
    fragment_id = file_name[:-3]
    category = category_of(fragment_id)
    return {
        "id": fragment_id,
        "file": file_name,
        "category": category,
        "topic": fragment_id[len(category) + 1:] if category != "other" else fragment_id,
        "name": fields["name"],
        "description": fields["description"],
        "cc_version": fields["ccVersion"],
        "meta": {key: value for key, value in fields.items() if key not in REQUIRED_FIELDS},
        "sha256": hashlib.sha256(raw).hexdigest(),
        "body": text[match.end():].strip("\n"),
    }


def build(files, license_text, commit, fetched_at):
    """Собирает JSONL и манифест.

    :param files: словарь `имя файла -> байты`.
    :param license_text: текст LICENSE.
    :param commit: полный SHA коммита.
    :param fetched_at: дата сборки (ISO).
    :return: (байты JSONL, словарь манифеста, список записей).
    """
    if not license_text:
        raise SystemExit("в архиве нет файла LICENSE — лицензия обязана ехать с фрагментами")
    records = [parse_fragment(name, raw) for name, raw in sorted(files.items())]
    if not records:
        raise SystemExit("в архиве нет ни одного system-prompts/*.md")
    lines = [json.dumps(record, ensure_ascii=False, separators=(",", ":")) for record in records]
    archive_bytes = ("\n".join(lines) + "\n").encode("utf-8")
    categories = {}
    for record in records:
        categories[record["category"]] = categories.get(record["category"], 0) + 1
    notice = next(
        (line.strip() for line in license_text.splitlines() if line.strip().startswith("Copyright")),
        "",
    )
    manifest = {
        "source": SOURCE_URL,
        "commit": commit,
        "license": "MIT",
        "license_notice": notice,
        "fetched_at": fetched_at,
        "fragment_count": len(records),
        "jsonl_sha256": hashlib.sha256(archive_bytes).hexdigest(),
        "jsonl_bytes": len(archive_bytes),
        "categories": dict(sorted(categories.items())),
    }
    return archive_bytes, manifest, records


def main():
    parser = argparse.ArgumentParser(
        description="Снапшот архива промптов Claude Code в ресурс приложения.",
    )
    parser.add_argument("--commit", required=True, help="полный SHA коммита в Piebald-AI/claude-code-system-prompts")
    parser.add_argument("--source-dir", help="локальная распакованная копия архива (без сети)")
    parser.add_argument("--out", default=str(OUTPUT_DIR), help="каталог ресурса (по умолчанию — в дереве исходников)")
    args = parser.parse_args()

    commit = args.commit.strip().lower()
    if not COMMIT_SHA.fullmatch(commit):
        raise SystemExit("--commit должен быть полным SHA-1 из 40 шестнадцатеричных цифр")

    if args.source_dir:
        files, license_text = read_source_dir(args.source_dir)
    else:
        archive_path = download(commit)
        try:
            files, license_text = read_tarball(archive_path)
        finally:
            archive_path.unlink(missing_ok=True)
            archive_path.parent.rmdir()

    fetched_at = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    archive_bytes, manifest, records = build(files, license_text, commit, fetched_at)

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / f"{ARCHIVE_NAME}.jsonl").write_bytes(archive_bytes)
    (out / f"{ARCHIVE_NAME}_manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    (out / f"{ARCHIVE_NAME}_LICENSE.txt").write_text(license_text, encoding="utf-8")

    unknown = [record["id"] for record in records if record["category"] == "other"]
    print(f"фрагментов: {manifest['fragment_count']}")
    for category, count in manifest["categories"].items():
        print(f"  {category}: {count}")
    print(f"jsonl: {manifest['jsonl_bytes']} байт, sha256 {manifest['jsonl_sha256']}")
    print(f"каталог: {out}")
    if unknown:
        print("ВНИМАНИЕ: неизвестные префиксы, добавьте категорию в CATEGORIES:", file=sys.stderr)
        for fragment_id in unknown:
            print(f"  {fragment_id}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
