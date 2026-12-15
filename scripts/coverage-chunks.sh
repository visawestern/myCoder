#!/bin/bash
# Chunked code-coverage run: each chunk is a separate swift-test process, so
# a blocked main-actor suite cannot poison the whole run. All profraw files
# are merged once at the end.
#
# Usage: scripts/coverage-chunks.sh <scratch-path> <chunks> <out.json>
set -euo pipefail

SCRATCH="${1:-/tmp/mycoder-cov-full}"
CHUNKS="${2:-12}"
OUT="${3:-/tmp/cov_chunks.json}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CODECOV="$SCRATCH/x86_64-apple-macosx/debug/codecov"
BIN="$SCRATCH/x86_64-apple-macosx/debug/myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests"
RAW=/tmp/mycoder-cov-chunks
rm -rf "$RAW" && mkdir -p "$RAW"

NAMES=()
while IFS= read -r suite_name; do
    NAMES+=("$suite_name")
done < <(python3 - "$ROOT" <<'PY'
import glob, re, sys
root = sys.argv[1]
names = []
# Все автоматические тестовые цели: myCoder/Tests, CoreTests, StorageTests,
# ServicesTests, LintTests. ManualTests сюда не входят.
for path in sorted(glob.glob(root + '/myCoder/*Tests/**/*.swift', recursive=True)):
    if '/myCoder/ManualTests/' in path:
        continue
    text = open(path, errors='replace').read()
    # swift-testing --filter matches the SUITE TYPE name, not the display name.
    for match in re.finditer(r'(?m)^@Suite[^\n]*\n(?:@[^\n]*\n)*struct (\w+)', text):
        names.append(match.group(1))
    # XCTest classes are filtered by their class name too. Skipping them
    # silently undercounts real tests (15 files / 63 tests in this repo).
    for match in re.finditer(r'(?m)^(?:final\s+)?class (\w+)\s*:\s*XCTestCase\b', text):
        names.append(match.group(1))
for name in sorted(set(names)):
    print(name)
PY
)

TOTAL=${#NAMES[@]}
PER=$(( (TOTAL + CHUNKS - 1) / CHUNKS ))
LOG=/tmp/coverage-chunks.log
: > "$LOG"

start=0
idx=0
while (( start < TOTAL )); do
    idx=$((idx + 1))
    end=$((start + PER))
    (( end > TOTAL )) && end=$TOTAL
    pattern=$(python3 - "$start" "$end" "${NAMES[@]}" <<'PY'
import re, sys
start, end = int(sys.argv[1]), int(sys.argv[2])
print('|'.join(re.escape(n) for n in sys.argv[3 + start:3 + end]))
PY
)
    echo "[$idx/$CHUNKS] suites $start..$((end-1))" | tee -a "$LOG"
    swift test --scratch-path "$SCRATCH" --enable-code-coverage --filter "$pattern" >>"$LOG" 2>&1 || {
        echo "chunk $idx failed; see $LOG" >&2
    }
    part=0
    for raw in "$CODECOV"/*.profraw; do
        [[ -e "$raw" ]] || continue
        part=$((part + 1))
        cp "$raw" "$RAW/chunk-$idx-$part.profraw"
        rm -f "$raw"
    done
    start=$end
done

echo "merged profraw files: $(ls "$RAW"/*.profraw 2>/dev/null | wc -l)" | tee -a "$LOG"
"$ROOT/scripts/coverage-report.sh" "$RAW" "$BIN" "$OUT" | tee -a "$LOG"
