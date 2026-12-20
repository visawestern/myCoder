#!/bin/bash
# Книга улучшений, п. 4.1: собрать предупреждения строгой проверки
# конкурентности по каждой цели, не меняя Package.swift.
#
# Запуск на Mac из корня репозитория:
#   ./scripts/concurrency-audit.sh            # строгая проверка (Swift 5)
#   ./scripts/concurrency-audit.sh --swift6   # то же в режиме языка Swift 6
# Результат: docs/fixes/concurrency-audit/<Цель>.log — уникальные
# предупреждения и ошибки из исходников этой цели (пути от корня репозитория),
# плюс summary.txt со счётчиками. Сборка идёт в отдельном кэше
# (.build-concurrency-audit), основной .build не трогается.
set -uo pipefail
cd "$(dirname "$0")/.."

mode_flags=(-Xswiftc -strict-concurrency=complete)
mode_name="strict-concurrency=complete"
if [[ "${1:-}" == "--swift6" ]]; then
    mode_flags+=(-Xswiftc -swift-version -Xswiftc 6)
    mode_name="$mode_name, swift-version 6"
fi

out="docs/fixes/concurrency-audit"
mkdir -p "$out"
root="$(pwd)/"
summary="$out/summary.txt"
{
    echo "Concurrency audit ($mode_name)"
    echo "Commit: $(git rev-parse --short HEAD)"
    echo "Date: $(date -u +%Y-%m-%dT%H:%MZ)"
} > "$summary"

# Цель и каталог её исходников (как в Package.swift).
targets=(
    "MyCoderCore:myCoder/Sources/Core"
    "MyCoderStorage:myCoder/Sources/Storage"
    "MyCoderServicesLogging:myCoder/Sources/ServicesLogging"
    "MyCoderServicesExecution:myCoder/Sources/ServicesExecution"
    "MyCoderServices:myCoder/Sources/ServicesLayer"
    "MyCoderUI:myCoder/Sources/UILayer"
    "myCoder:myCoder/Sources/AppEntry"
)

for entry in "${targets[@]}"; do
    target="${entry%%:*}"
    dir="${entry#*:}"
    log="$out/$target.log"
    echo "== $target"
    raw="$(swift build --scratch-path .build-concurrency-audit --target "$target" \
        "${mode_flags[@]}" 2>&1)"
    status=$?
    # Только диагностика из исходников этой цели, без дублей между проходами.
    printf '%s\n' "$raw" \
        | grep -E "^${root}${dir}/.*: (warning|error): " \
        | sed "s|^${root}||" \
        | sort -u > "$log"
    warnings=$(grep -c ": warning: " "$log")
    errors=$(grep -c ": error: " "$log")
    echo "$target: build status $status, warnings $warnings, errors $errors" | tee -a "$summary"
done
echo "Logs: $out (commit and push them for the fix pass)."
