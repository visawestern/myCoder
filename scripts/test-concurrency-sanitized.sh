#!/bin/bash
# Run the focused ThreadSanitizer suites for improvement-book item 4.2.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    printf '%s\n' "Usage: ./scripts/test-concurrency-sanitized.sh" \
        "Runs the production macOS SwiftPM suites for the remaining Sendable exceptions and the three 1,000-operation stresses."
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    "") ;;
    *) usage >&2; exit 2 ;;
esac
if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' "The myCoder package requires the native macOS SDK for this full run." >&2
    exit 2
fi

# Do not inherit sanitizer suppressions or a caller-supplied stdio fixture log.
export TSAN_OPTIONS="halt_on_error=1:exitcode=66"
unset MCP_TEST_LOG
report_dir=$(mktemp -d "${TMPDIR:-/tmp}/mc-tsan.XXXXXXXX")
trap 'rm -rf -- "$report_dir"' EXIT
failures=""

run_suite() {
    local target="$1"
    local filter="$2"
    local minimum="$3"
    local report="$report_dir/$target.log"
    printf '\n--- %s (%s) ---\n' "$target" "$filter"
    if ! ./scripts/test-module.sh "$target" --sanitize=thread --filter "$filter" 2>&1 | tee "$report"; then
        failures="$failures $target"
    elif ! awk -v minimum="$minimum" '
        /Test run with [0-9]+ tests? in [0-9]+ suites? passed/ {
            if (match($0, /with [0-9]+/)) passed += substr($0, RSTART + 5, RLENGTH - 5)
        }
        END { exit (passed < minimum) }
    ' "$report"; then
        # SwiftPM also exits zero when a filter matches no tests.
        printf '%s: did not confirm at least %s Swift Testing tests.\n' "$target" "$minimum" >&2
        failures="$failures $target"
    fi
}

run_suite MyCoderStorageTests DatabaseManagerConcurrencyTests 4
run_suite MyCoderServicesExecutionTests DeadlineTimerConcurrencyTests 3
run_suite MyCoderServicesLoggingTests LoggingConcurrencyStressTests 2
run_suite MyCoderServicesTests 'StdioMCPSessionConcurrencyTests|QuotaGateStressTests' 4

if [[ -n "$failures" ]]; then
    printf 'ThreadSanitizer suites failed:%s\n' "$failures" >&2
    exit 1
fi
printf '\nAll four ThreadSanitizer target runs passed.\n'
