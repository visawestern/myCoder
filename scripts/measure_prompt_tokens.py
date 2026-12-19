#!/usr/bin/env python3
"""Пересчёт замера п. 1.7 настоящим BPE-токенизатором.

Тест PromptReductionMeasurementTests при MYCODER_PROMPT_MEASURE_DIR=<dir>
сохраняет пары промптов «<маршрут>-<режим>-small.txt» и «...-full.txt».
Скрипт считает обе стороны одним и тем же токенизатором tiktoken
(по умолчанию o200k_base) и печатает отношение. Код выхода 1, если на
маршруте openai промпт маленькой модели не в 3+ раза короче полного.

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
    pairs = sorted(args.directory.glob("*-small.txt"))
    if not pairs:
        print(f"в {args.directory} нет файлов *-small.txt", file=sys.stderr)
        return 2
    failed = False
    for small_path in pairs:
        name = small_path.name[: -len("-small.txt")]
        full_path = small_path.with_name(f"{name}-full.txt")
        small = len(encoder.encode(small_path.read_text(encoding="utf-8")))
        full = len(encoder.encode(full_path.read_text(encoding="utf-8")))
        ratio = full / small if small else float("inf")
        enforced = name.startswith("openai-")
        verdict = "для отчёта" if not enforced else ("ok" if ratio >= 3 else "МЕНЬШЕ 3x")
        failed = failed or (enforced and ratio < 3)
        print(f"{name}: small={small} full={full} ({args.encoding}) ratio={ratio:.2f} {verdict}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
