#!/bin/bash
# Build/run one automatic SwiftPM test target in its private incremental cache.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    cat <<'EOF'
Usage: ./scripts/test-module.sh TEST_TARGET [SwiftPM test options]
Examples:
  ./scripts/test-module.sh MyCoderCoreTests
  ./scripts/test-module.sh MyCoderServicesTests --filter TurnToolContractTests
Only one automatic test target and its dependencies are built. Its cache is
separate from full-suite tests, and --skip-build is not accepted on this path.
Use ./scripts/run-tests-only.sh --all for the full automatic test workflow.
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    ""|*[!a-zA-Z0-9_]*|myCoderManualTests) usage >&2; exit 2 ;;
esac
target="$1"
shift
parallel_option_set=false
for arg in "$@"; do
    case "$arg" in
        --parallel|--no-parallel) parallel_option_set=true ;;
        --skip-build|--skip-build=*|--scratch-path|--scratch-path=*|--package-path|--package-path=*|-C*)
            echo "The scoped test command does not accept $arg." >&2
            exit 2
            ;;
    esac
done

unset MYCODER_INCREMENTAL_RELEASE
export MYCODER_SCOPED_TEST_TARGET="$target"
command=(swift test --scratch-path ".build/module-tests/$target")
# AppKit's native feed fixtures share the main run loop and render pools. Running
# these suites concurrently can prevent their offscreen windows from settling.
# Keep compilation jobs and explicitly requested test execution modes unchanged.
if [[ "$target" == MyCoderPassiveUITests && "$parallel_option_set" == false ]]; then
    command+=(--no-parallel)
fi
if [[ "${MYCODER_DISABLE_SPM_SANDBOX:-0}" == 1 ]]; then
    command+=(--disable-sandbox)
fi
# ProjectDatabaseManager keeps the test SQLite database under TMPDIR.
# Keep the SwiftPM cache warm, but never share a database with another run.
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mc.XXXXXXXX")
trap 'rm -rf -- "$test_tmp"' EXIT
status=0
MYCODER_DEFAULTS_MANIFEST="$test_tmp" MYCODER_TEST_TMP="$test_tmp" TMPDIR="$test_tmp/" "${command[@]}" "$@" || status=$?
cleanup_status=0
python3 "$PWD/scripts/finish_test_defaults.py" "$test_tmp" || cleanup_status=$?
# A cleanup error still fails an otherwise green run, but cannot erase Swift's failure.
if [ "$status" -ne 0 ]; then exit "$status"; fi
exit "$cleanup_status"
