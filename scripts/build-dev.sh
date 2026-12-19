#!/bin/bash
# Incremental compile without packaging, signing, installing or testing.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    cat <<'EOF'
Usage: ./scripts/build-dev.sh [--target NAME] [SwiftPM build options]
Examples:
  ./scripts/build-dev.sh
  ./scripts/build-dev.sh --target MyCoderUI --verbose
  ./scripts/build-dev.sh --target MyCoderServices --jobs 4
The default compiles the myCoder product in debug. SwiftPM owns dependency
and cache invalidation; no files are skipped based on the Git working tree.
Each build mode has an isolated development cache, separate from releases.
Use ./build-app.sh when you need a packaged, signed release .app.
EOF
}

selection=(--product myCoder)
scratch=".build/dev-app"
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --target)
        if [[ -z "${2:-}" || "$2" == -* ]]; then
            usage >&2
            exit 2
        fi
        case "$2" in
            *[!a-zA-Z0-9_]*) usage >&2; exit 2 ;;
        esac
        selection=(--target "$2")
        scratch=".build/dev-targets/$2"
        shift 2
        ;;
    --) shift ;;
esac

for arg in "$@"; do
    case "$arg" in
        --target|--target=*|--product|--product=*|--build-tests|--scratch-path|--scratch-path=*|--package-path|--package-path=*|-C*)
            echo "The development command does not accept $arg here." >&2
            exit 2
            ;;
    esac
done

# Do not inherit either opt-in profile.
unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE
command=(swift build "${selection[@]}" --scratch-path "$scratch")
if [[ "${MYCODER_DISABLE_SPM_SANDBOX:-0}" == 1 ]]; then
    command+=(--disable-sandbox)
fi
exec "${command[@]}" "$@"
