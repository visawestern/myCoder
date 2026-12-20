#!/bin/bash
# Книга улучшений, п. 4.1: собрать предупреждения строгой проверки
# конкурентности по каждой цели, не меняя Package.swift.
#
# Запуск на Mac из корня репозитория:
#   ./scripts/concurrency-audit.sh            # строгая проверка (Swift 5)
#   ./scripts/concurrency-audit.sh --swift6   # то же в режиме языка Swift 6
#   ./scripts/concurrency-audit.sh --gate     # Swift 6, все цели и тесты, без предупреждений
# Результат: docs/fixes/concurrency-audit/<Цель>.log — уникальные
# предупреждения и ошибки из исходников этой цели (пути от корня репозитория),
# плюс summary.txt со счётчиками. Сборка идёт в отдельном кэше
# (.build-concurrency-audit), основной .build не трогается.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: ./scripts/concurrency-audit.sh [--swift6 | --gate]"
}
if [[ "$#" -gt 1 ]]; then usage >&2; exit 2; fi
mode_flags=(-Xswiftc -strict-concurrency=complete)
mode_name="strict-concurrency=complete"
gate=0
case "${1:-}" in
    "") ;;
    --swift6|--gate)
        mode_flags+=(-Xswiftc -swift-version -Xswiftc 6)
        mode_name="$mode_name, swift-version 6"
        if [[ "$1" == "--gate" ]]; then
            gate=1
            mode_flags+=(-Xswiftc -warnings-as-errors)
            mode_name="$mode_name, warnings-as-errors, all manifest targets"
            # A previous scoped test invocation must not omit other targets.
            unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE
        fi
        ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

out="docs/fixes/concurrency-audit"
mkdir -p "$out"
root="$(pwd)/"
summary="$out/summary.txt"
revision=$(git rev-parse --short HEAD)
{
    echo "Concurrency audit ($mode_name)"
    echo "Commit: $revision"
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

if (( gate )); then
    # Read the same manifest evaluated by SwiftPM; guessing directories silently
    # missed test targets when they were moved or added to the package.
    manifest_error="$out/manifest.log"
    if ! manifest="$(swift package --scratch-path .build-concurrency-audit dump-package 2>"$manifest_error")"; then
        echo "Could not enumerate SwiftPM targets. See $manifest_error." | tee -a "$summary" >&2
        exit 1
    fi
    if grep -Eq '(^|: )warning: ' "$manifest_error"; then
        echo "The SwiftPM manifest emitted warnings. See $manifest_error." | tee -a "$summary" >&2
        exit 1
    fi
    if ! target_rows="$(printf '%s\n' "$manifest" | python3 -c '
import json
import re
import sys
from pathlib import PurePosixPath

targets = json.load(sys.stdin)["targets"]
if not any(target["type"] == "test" for target in targets):
    raise SystemExit("Manifest contains no test targets; refusing a partial gate.")
seen = set()
for target in targets:
    name = target["name"]
    default_directory = "Tests" if target["type"] == "test" else "Sources"
    directory = target.get("path") or f"{default_directory}/{name}"
    relative = PurePosixPath(directory)
    if (not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", name)
        or name in seen or relative.is_absolute() or ".." in relative.parts
        or any(char in directory for char in ":\r\n")
        or not relative.parts):
        raise SystemExit(f"Invalid SwiftPM audit target or path: {name!r}, {directory!r}")
    seen.add(name)
    print(f"{name}:{relative}")
' 2>>"$manifest_error")"; then
        echo "Could not read the full target graph. See $manifest_error." | tee -a "$summary" >&2
        exit 1
    fi
    targets=()
    while IFS= read -r entry; do
        targets+=("$entry")
    done <<< "$target_rows"
fi

failed=0
for entry in "${targets[@]}"; do
    target="${entry%%:*}"
    dir="${entry#*:}"
    log="$out/$target.log"
    echo "== $target"
    status=0
    raw="$(swift build --scratch-path .build-concurrency-audit --target "$target" \
        "${mode_flags[@]}" 2>&1)" || status=$?
    # Только диагностика из исходников этой цели, без дублей между проходами.
    printf '%s\n' "$raw" \
        | AUDIT_ROOT="$root" AUDIT_PREFIX="$root$dir/" awk '
            BEGIN { prefix = ENVIRON["AUDIT_PREFIX"]; rootlen = length(ENVIRON["AUDIT_ROOT"]) }
            index($0, prefix) == 1 && /: (warning|error): / { print substr($0, rootlen + 1) }
        ' \
        | sort -u > "$log"
    warnings=$(awk '/: warning: / { n++ } END { print n + 0 }' "$log")
    errors=$(awk '/: error: / { n++ } END { print n + 0 }' "$log")
    if (( status != 0 )); then
        failed=1
        if (( errors == 0 )); then
            {
                echo "Build failed (exit $status); no errors were attributed to $target sources."
                printf '%s\n' "$raw" | awk '
                    /^((fatal )?error|warning): / || /: (fatal )?error: / ||
                    /swift: (command not found|No such file or directory)$/ {
                        if (++shown <= 20) print
                    }
                '
            } >> "$log"
        fi
    fi
    if (( gate && status == 0 )) && grep -Eq '(^|: )warning: ' <<< "$raw"; then
        # SwiftPM/runners can issue warnings outside the target and exit zero.
        failed=1
        if (( warnings == 0 )); then
            grep -E '(^|: )warning: ' <<< "$raw" >> "$log"
        fi
        echo "$target: strict gate rejected build warnings" | tee -a "$summary"
    fi
    echo "$target: build status $status, warnings $warnings, errors $errors" | tee -a "$summary"
done
echo "Logs: $out (commit and push them for the fix pass)."
exit "$failed"
