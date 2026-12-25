#!/bin/bash
# ./scripts/run-tests-only.sh                   # changed modules, private caches
# ./scripts/run-tests-only.sh --plan            # show selection only
# ./scripts/run-tests-only.sh --since HEAD~3    # include recent commits
# ./scripts/run-tests-only.sh --module MyCoderServicesTests --filter TurnToolContractTests
# ./scripts/run-tests-only.sh --all             # full automatic test suite
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

AUTOMATIC_TARGETS='MyCoderCoreTests|MyCoderStorageTests|MyCoderServicesExecutionTests|MyCoderServicesLoggingTests|MyCoderPassiveServicesTests|MyCoderServicesTests|MyCoderLintTests|MyCoderPassiveUITests|myCoderTests'
if [[ "${1:-}" == --module ]]; then
    if [[ ! "${2:-}" =~ ^($AUTOMATIC_TARGETS)(,($AUTOMATIC_TARGETS))*$ ]]; then
        echo "Выберите тестовый модуль: $AUTOMATIC_TARGETS" >&2
        exit 2
    fi
    IFS=',' read -r -a modules <<< "$2"
    shift 2
    seen=','
    for target in "${modules[@]}"; do
        case "$seen" in
            *",$target,"*) continue ;;
        esac
        seen="$seen$target,"
        "$SCRIPT_DIR/test-module.sh" "$target" --jobs 8 "$@"
    done
    exit 0
fi
# Explicit options that require the normal full-suite artifact keep that behavior.
case "${1:-}" in
    --all) shift ;;
    --skip-build|--enable-code-coverage|--show-codecov-path|--list-tests) ;;
    *) exec python3 -B "$SCRIPT_DIR/changed_test_modules.py" "$@" ;;
esac
unset MYCODER_SCOPED_TEST_TARGET
# Multiple --filter patterns are joined with OR. Exclude manual tests separately
# so an explicit suite filter never expands to all automatic tests.
# Give databases and the defaults ledger the same private root, as in the
# module runner. Foundation may ignore TMPDIR on macOS; ProjectDatabaseManager
# also needs the explicit test-only override.
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mc-full.XXXXXXXX")
trap 'rm -rf -- "$test_tmp"' EXIT
status=0
MYCODER_DEFAULTS_MANIFEST="$test_tmp" MYCODER_TEST_TMP="$test_tmp" TMPDIR="$test_tmp/" \
    swift test --jobs 8 --disable-sandbox --skip '^myCoderManualTests\.' "$@" || status=$?
cleanup_status=0
python3 "$SCRIPT_DIR/finish_test_defaults.py" "$test_tmp" || cleanup_status=$?
# Cleanup still must succeed, but a test error is the primary failure.
if [ "$status" -ne 0 ]; then exit "$status"; fi
exit "$cleanup_status"
