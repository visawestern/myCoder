#!/bin/bash
# Книга улучшений, п. 4.1: собрать предупреждения строгой проверки
# конкурентности по каждой цели, не меняя Package.swift.
#
# Запуск на Mac из корня репозитория:
#   ./scripts/concurrency-audit.sh            # строгая проверка (Swift 5)
#   ./scripts/concurrency-audit.sh --swift6   # то же в режиме языка Swift 6
#   ./scripts/concurrency-audit.sh --gate     # проверить реальный режим Swift 6 каждой цели
# --swift6 принудительно проверяет готовность исходников к миграции;
# --gate не подменяет режим манифеста и требует команды компилятора всех целей.
# Результат: docs/fixes/concurrency-audit/<Цель>.log — уникальные
# предупреждения и ошибки из исходников этой цели (пути от корня репозитория),
# плюс summary.txt со счётчиками. Сборка идёт в отдельном кэше
# (.build-concurrency-audit; --gate использует новый временный кэш),
# основной .build не трогается.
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
    --swift6)
        mode_flags+=(-Xswiftc -swift-version -Xswiftc 6)
        mode_name="$mode_name, swift-version 6"
        ;;
    --gate)
        gate=1
        mode_flags+=(-v -Xswiftc -warnings-as-errors)
        mode_name="$mode_name, manifest Swift 6, warnings-as-errors, all manifest targets"
        # A previous scoped test invocation must not omit other targets.
        unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE
        ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

scratch=.build-concurrency-audit
if (( gate )); then
    # A reused SwiftPM cache can skip all compiler commands for a target.
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/mycoder-concurrency.XXXXXXXX")"
    trap 'rm -rf -- "$scratch"' EXIT
    compiler_trace="$scratch/swiftc.commands"
    : > "$compiler_trace"
fi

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
    if ! manifest="$(swift package --scratch-path "$scratch" dump-package 2>"$manifest_error")"; then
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
    raw="$(swift build --scratch-path "$scratch" --target "$target" \
        "${mode_flags[@]}" 2>&1)" || status=$?
    if (( gate )); then
        # Commands from transitive targets can appear before their own build.
        # Verify once against the complete graph, not once per build invocation.
        while IFS= read -r line; do
            printf '%s\n' "$line" >> "$compiler_trace"
        done < <(grep -F -- '-module-name' <<< "$raw")
    fi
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
    if (( gate && status == 0 )); then
        # SwiftPM -v writes its manifest compiler command with a warning
        # prefix, even for a clean manifest. Ignore only that command shape.
        build_warnings="$(python3 -c '
import re
import shlex
import sys
from pathlib import Path

def manifest_trace(line):
    match = re.fullmatch(r"warning: \x27[^\x27]+\x27: (.+)", line)
    if not match:
        return False
    try:
        args = shlex.split(match[1])
    except ValueError:
        return False
    if not args or Path(args[0]).name != "swift-frontend" or args[1:3] != ["-frontend", "-c"]:
        return False
    args_by_flag = dict(zip(args, args[1:]))
    manifest = Path(args_by_flag.get("-primary-file", ""))
    return (manifest.is_absolute()
            and re.fullmatch(r"Package(?:@swift-[0-9.]+)?[.]swift", manifest.name)
            and args_by_flag.get("-module-name") == "main"
            and re.fullmatch(r"[0-9]+(?:[.][0-9]+)+", args_by_flag.get("-package-description-version", ""))
            and "-o" in args_by_flag)

for line in sys.stdin.read().splitlines():
    if re.search(r"(^|: )warning: ", line) and not manifest_trace(line):
        print(line)
' <<< "$raw")"
        if [[ -n "$build_warnings" ]]; then
            # SwiftPM/runners can issue real warnings outside the target and exit zero.
            failed=1
            if (( warnings == 0 )); then
                printf '%s\n' "$build_warnings" >> "$log"
            fi
            echo "$target: strict gate rejected build warnings" | tee -a "$summary"
        fi
    fi
    echo "$target: build status $status, warnings $warnings, errors $errors" | tee -a "$summary"
done
if (( gate )); then
    if ! python3 - "$compiler_trace" "$target_rows" <<'PYMODE' | tee "$out/compiler-modes.txt" | tee -a "$summary"; then
import shlex
import sys
from collections import defaultdict
from pathlib import Path

trace, target_rows = sys.argv[1:]
expected = [row.split(":", 1)[0] for row in target_rows.splitlines()]
observed = defaultdict(set)
for line in Path(trace).read_text(encoding="utf-8").splitlines():
    try:
        args = shlex.split(line)
    except ValueError:
        continue
    if not args or Path(args[0]).name != "swiftc":
        continue
    modules = [right for left, right in zip(args, args[1:]) if left == "-module-name"]
    if len(modules) != 1 or modules[0] not in expected:
        continue
    modes = tuple(right for left, right in zip(args, args[1:]) if left == "-swift-version")
    observed[modules[0]].add(modes)

failed = False
for target in expected:
    modes = observed[target]
    if modes == {("6",)}:
        print(f"{target}: actual swiftc mode 6")
        continue
    failed = True
    detail = ", ".join(" ".join(seq) or "unspecified" for seq in sorted(modes))
    print(f"{target}: cannot confirm Swift 6 (actual swiftc modes: {detail or 'no invocation'})")
sys.exit(failed)
PYMODE
        failed=1
    fi
fi
echo "Logs: $out (commit and push them for the fix pass)."
exit "$failed"
