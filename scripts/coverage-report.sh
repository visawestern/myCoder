#!/bin/bash
# Мера покрытия myCoder/Sources без Views/ и checkouts/.
# Использование: scripts/coverage-report.sh <codecov-dir> <test-binary> <output.json>
# Пример:
#   scripts/coverage-report.sh \
#     /tmp/mycoder-cov-full/x86_64-apple-macosx/debug/codecov \
#     /tmp/mycoder-cov-full/x86_64-apple-macosx/debug/myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests \
#     /tmp/cov_report.json
set -euo pipefail

CODECOV="${1:?codecov dir}"
BIN="${2:?test binary}"
OUT="${3:?output json}"
XC=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
DATA="$(mktemp -t mycoder-cov.XXXXXXXX).profdata"

"$XC/llvm-profdata" merge -sparse "$CODECOV"/*.profraw -o "$DATA"
"$XC/llvm-cov" export "$BIN" -instr-profile="$DATA" -format=text > "$OUT"

python3 - "$OUT" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
totals = {"lines": [0, 0], "functions": [0, 0], "regions": [0, 0]}
for entry in report["data"][0]["files"]:
    name = entry["filename"]
    if "/myCoder/Sources/" not in name or "/Views/" in name or "/checkouts/" in name:
        continue
    for key, pair in totals.items():
        pair[0] += entry["summary"][key]["covered"]
        pair[1] += entry["summary"][key]["count"]
for key, (covered, count) in totals.items():
    pct = 100.0 * covered / count if count else 0.0
    print(f"{key}: {covered}/{count} = {pct:.2f}%")
PY
rm -f "$DATA"
