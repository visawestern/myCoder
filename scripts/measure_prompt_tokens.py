#!/usr/bin/env python3
"""Пересчёт замера п. 1.7 настоящим BPE-токенизатором.

Тест PromptReductionMeasurementTests при MYCODER_PROMPT_MEASURE_DIR=<dir>
сохраняет пары промптов «<маршрут>-<режим>-small.txt» и «...-full.txt».
Скрипт считает обе стороны одним и тем же токенизатором tiktoken
(по умолчанию o200k_base) и печатает отношение. Код выхода 1, если на
маршруте openai промпт маленькой модели не в 3+ раза короче полного.
Код 2 означает непригодный вход: нет пары Direct/openai, пара неполная
или один из промптов не содержит текста.

Пример:
    MYCODER_PROMPT_MEASURE_DIR=/tmp/prompt-measure \
        swift test --filter PromptReductionMeasurementTests
    python3 -m pip install tiktoken
    python3 scripts/measure_prompt_tokens.py /tmp/prompt-measure
"""
import argparse
import pathlib
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("directory", type=pathlib.Path)
    parser.add_argument("--encoding", default="o200k_base")
    args = parser.parse_args()
    try:
        import tiktoken
    except ImportError:
        print("tiktoken не установлен: python3 -m pip install tiktoken", file=sys.stderr)
        return 2
    encoder = tiktoken.get_encoding(args.encoding)
    small_paths = {path.name.removesuffix("-small.txt"): path for path in args.directory.glob("*-small.txt")}
    full_paths = {path.name.removesuffix("-full.txt"): path for path in args.directory.glob("*-full.txt")}
    if small_paths.keys() != full_paths.keys():
        for name in sorted(small_paths.keys() - full_paths.keys()):
            print(f"нет второй половины пары: {name}-full.txt", file=sys.stderr)
        for name in sorted(full_paths.keys() - small_paths.keys()):
            print(f"нет второй половины пары: {name}-small.txt", file=sys.stderr)
        return 2

    direct_names = {name for name in small_paths if name.startswith("openai-") and name != "openai-"}
    if not direct_names:
        print(f"в {args.directory} нет пары для Direct/openai", file=sys.stderr)
        return 2

    measurements = []
    for name in sorted(small_paths):
        counts = []
        for path in (small_paths[name], full_paths[name]):
            try:
                prompt = path.read_text(encoding="utf-8")
                count = len(encoder.encode(prompt)) if prompt.strip() else 0
            except (OSError, ValueError) as error:
                print(f"не удалось обработать {path.name}: {error}", file=sys.stderr)
                return 2
            if count == 0:
                print(f"пустой промпт: {path.name}", file=sys.stderr)
                return 2
            counts.append(count)
        measurements.append((name, *counts))

    failed = False
    for name, small, full in measurements:
        ratio = full / small
        enforced = name in direct_names
        enough = full >= 3 * small
        verdict = "для отчёта" if not enforced else ("ok" if enough else "МЕНЬШЕ 3x")
        failed = failed or (enforced and not enough)
        print(f"{name}: small={small} full={full} ({args.encoding}) ratio={ratio:.2f} {verdict}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
