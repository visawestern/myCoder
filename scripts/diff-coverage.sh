#!/bin/bash
# Покрытие изменённых строк (книга улучшений, п. 6.5): прогон тестов с
# покрытием, llvm-cov export в lcov и сверка с git diff против базовой ветки.
#
# Использование:
#   ./scripts/diff-coverage.sh                 # база origin/main
#   ./scripts/diff-coverage.sh <base-ref>      # своя база
#   THRESHOLD=90 ./scripts/diff-coverage.sh    # свой порог
#   SKIP_TESTS=1 ./scripts/diff-coverage.sh    # переиспользовать готовый прогон
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BASE="${1:-origin/main}"
THRESHOLD="${THRESHOLD:-95}"

# Swift may leave empty macOS preference files after clearing a test suite.
# Reuse the registered-fixture sweep, without changing coverage flags or scope.
run_coverage_tests() (
    manifest=$(mktemp -d "${TMPDIR:-/tmp}/mc-coverage-defaults.XXXXXXXX") || exit 1
    trap 'rm -rf -- "$manifest"' EXIT
    test_status=0
    cleanup_status=0
    swift_test_env=("MYCODER_DEFAULTS_MANIFEST=$manifest")
    # Match the existing shard runner on the small GitHub-hosted ARM64 Mac.
    # Limit admissions, not discovered cases or their timeouts.
    if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ "${RUNNER_OS:-}" = "macOS" ] &&
       [ "${RUNNER_ARCH:-}" = "ARM64" ] && [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ]; then
        case "$(swift --version 2>/dev/null)" in
            "Apple Swift version 6.3.3 ("*)
                swift_test_env+=("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2")
                echo "━━━ macOS CI: не более 2 активных кейсов Swift Testing; состав прогона не меняется"
                ;;
        esac
    fi
    env "${swift_test_env[@]}" swift test --enable-code-coverage || test_status=$?
    python3 -B "$ROOT/scripts/finish_test_defaults.py" "$manifest" || cleanup_status=$?
    if [ "$test_status" -ne 0 ]; then exit "$test_status"; fi
    exit "$cleanup_status"
)

if [ "${SKIP_TESTS:-0}" != "1" ]; then
    echo "━━━ swift test --enable-code-coverage"
    run_coverage_tests || exit "$?"
fi

if ! CODECOV_JSON="$(swift test --show-codecov-path 2>/dev/null)" || [ -z "$CODECOV_JSON" ]; then
    echo "Не удалось определить путь к данным покрытия" >&2
    exit 1
fi
CODECOV_DIR="$(dirname "$CODECOV_JSON")"
PROFDATA="$CODECOV_DIR/default.profdata"
BINARY="$(dirname "$CODECOV_DIR")/myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests"
if [ ! -f "$PROFDATA" ] || [ ! -x "$BINARY" ]; then
    echo "нет данных покрытия: profdata=$PROFDATA binary=$BINARY"
    exit 1
fi

echo "━━━ llvm-cov export → $CODECOV_DIR/coverage.lcov"
xcrun llvm-cov export -instr-profile "$PROFDATA" "$BINARY" -format=lcov > "$CODECOV_DIR/coverage.lcov" || exit 1

if [ "$BASE" = "4b825dc642cb6eb9a060e54bf8d69288fbee4904" ]; then
    # Пустое дерево при первой публикации не имеет общего коммита с HEAD.
    range=("$BASE" HEAD)
else
    range=("$BASE...HEAD")
fi
echo "━━━ git diff ${range[*]}"
# Manifests are evaluated by SwiftPM, not instrumented by swift test.
# Verify the pinned bytes before omitting this third-party library from coverage.
python3 -B "$ROOT/scripts/verify_vendor_sqlite.py" || exit 1
# Coverage consumes a raw patch, not Git's configurable display. Attributes,
# text converters, ANSI escapes and altered path prefixes must not hide hunks.
git -c core.quotePath=false diff --unified=0 --inter-hunk-context=0 \
    --text --no-textconv --no-ext-diff --no-color --src-prefix=a/ --dst-prefix=b/ \
    "${range[@]}" -- '*.swift' \
    ':(top,exclude,literal)Package.swift' \
    ':(top,exclude,literal)vendor/SQLite.swift/Package.swift' \
    ':(top,exclude)vendor/SQLite.swift/Sources/SQLite/**' > "$CODECOV_DIR/change.diff" || exit 1

python3 "$ROOT/scripts/diff_coverage.py" \
    --lcov "$CODECOV_DIR/coverage.lcov" \
    --diff "$CODECOV_DIR/change.diff" \
    --root "$ROOT" \
    --llvm-binary "$BINARY" \
    --llvm-profile "$PROFDATA" \
    --threshold "$THRESHOLD"
