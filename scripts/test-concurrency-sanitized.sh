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
export MIMO_TEST_MODE=1 MYCODER_LIVE_TESTS=0 GIT_ALLOW_PROTOCOL=""
unset MCP_TEST_LOG
report_dir=$(mktemp -d "${TMPDIR:-/tmp}/mc-tsan.XXXXXXXX")
trap 'rm -rf -- "$report_dir"' EXIT
failures=""

run_suite() {
    local target="$1"
    local filter="$2"
    local report="$report_dir/$target.log"
    local receipt="$report_dir/$target.xml"
    printf '\n--- %s (%s) ---\n' "$target" "$filter"
    if ! ./scripts/test-module.sh "$target" --sanitize=thread --jobs 2 \
        --disable-xctest --no-parallel --filter "$filter" --xunit-output "$receipt" 2>&1 | tee "$report"; then
        failures="$failures $target"
    elif grep -Eq '(WARNING|FATAL|SUMMARY): ThreadSanitizer:|ThreadSanitizer: reported' "$report"; then
        printf '%s: ThreadSanitizer reported a problem even though the command exited zero.\n' "$target" >&2
        failures="$failures $target"
    elif ! python3 -B scripts/verify_concurrency_sanitized.py "$target" "$receipt"; then
        failures="$failures $target"
    fi
}

run_suite MyCoderStorageTests DatabaseManagerConcurrencyTests
run_suite MyCoderServicesExecutionTests DeadlineTimerConcurrencyTests
run_suite MyCoderServicesLoggingTests LoggingConcurrencyStressTests
run_suite MyCoderServicesTests 'StdioMCPSessionConcurrencyTests|QuotaGateStressTests'

if [[ -n "$failures" ]]; then
    printf 'ThreadSanitizer suites failed:%s\n' "$failures" >&2
    exit 1
fi
printf '\nAll four ThreadSanitizer target runs passed.\n'
