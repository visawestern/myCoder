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

if [ "${SKIP_TESTS:-0}" != "1" ]; then
    echo "━━━ swift test --enable-code-coverage"
    swift test --enable-code-coverage || exit 1
fi

CODECOV_JSON="$(swift test --show-codecov-path 2>/dev/null)"
CODECOV_DIR="$(dirname "$CODECOV_JSON")"
PROFDATA="$CODECOV_DIR/default.profdata"
BINARY="$(find .build -path '*.xctest/Contents/MacOS/*' -type f -perm +111 2>/dev/null | head -1)"
if [ ! -f "$PROFDATA" ] || [ -z "$BINARY" ]; then
    echo "нет данных покрытия: profdata=$PROFDATA binary=$BINARY"
    exit 1
fi

echo "━━━ llvm-cov export → $CODECOV_DIR/coverage.lcov"
xcrun llvm-cov export -instr-profile "$PROFDATA" "$BINARY" -format=lcov > "$CODECOV_DIR/coverage.lcov" || exit 1

echo "━━━ git diff $BASE...HEAD"
git diff --unified=0 "$BASE"...HEAD -- '*.swift' > "$CODECOV_DIR/change.diff"

python3 "$ROOT/scripts/diff_coverage.py" \
    --lcov "$CODECOV_DIR/coverage.lcov" \
    --diff "$CODECOV_DIR/change.diff" \
    --root "$ROOT" \
    --threshold "$THRESHOLD"
