#!/bin/bash
# A fresh SwiftPM resolution must not clone or fetch dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mycoder-offline-spm.XXXXXXXX")
cleanup() {
    local probe_status=$?
    local -a remove_options=(-rf)
    # Xcode can mount its read-only Metal toolchain inside the temporary HOME.
    # Clean the probe's own files without entering any mounted filesystem.
    case "$(uname -s)" in
        Darwin) remove_options+=(-x) ;;
        Linux) remove_options+=(--one-file-system) ;;
    esac
    if ! rm "${remove_options[@]}" -- "$scratch" 2>/dev/null; then
        printf 'Warning: could not completely clean SwiftPM probe scratch: %s\n' "$scratch" >&2
    fi
    # Cleanup is best effort; retain the actual dependency verification verdict.
    exit "$probe_status"
}
trap cleanup EXIT
mkdir -p "$scratch/bin" "$scratch/home" "$scratch/cache" "$scratch/config"
cat > "$scratch/bin/git" <<'GIT'
#!/bin/sh
# SwiftPM may ask for local revision metadata. Simulate a source archive
# without Git metadata, and fail the probe on every other Git invocation.
if [ "$#" -eq 5 ] && [ "$1" = "-C" ]; then
    case "$3 $4 $5" in
        "describe --exact-match --tags"|"rev-parse --verify HEAD") exit 128 ;;
    esac
fi
printf 'Unexpected SwiftPM Git invocation: %s\n' "$*" >> "$MYCODER_OFFLINE_GIT_TRACE"
exit 97
GIT
chmod +x "$scratch/bin/git"
export MYCODER_OFFLINE_GIT_TRACE="$scratch/git.trace"
export PATH="$scratch/bin:$PATH" GIT_ALLOW_PROTOCOL=''
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" XDG_CACHE_HOME="$scratch/cache" XDG_CONFIG_HOME="$scratch/config"
swift package --disable-sandbox --disable-dependency-cache --scratch-path "$scratch/build" resolve
swift package --disable-sandbox --disable-dependency-cache --scratch-path "$scratch/build" show-dependencies --format json > "$scratch/graph.json"
if [[ -e "$MYCODER_OFFLINE_GIT_TRACE" ]]; then
    cat "$MYCODER_OFFLINE_GIT_TRACE" >&2
    exit 1
fi
python3 - "$scratch/graph.json" <<'PY'
import json
from pathlib import Path
import sys

root = json.loads(Path(sys.argv[1]).read_text())
dependencies = root["dependencies"]
expected = Path("vendor/SQLite.swift").resolve()
if (len(dependencies) != 1 or dependencies[0]["identity"] != "sqlite.swift"
        or Path(dependencies[0]["path"]).resolve() != expected or dependencies[0]["dependencies"]):
    sys.exit("SwiftPM dependency graph differs from the offline SQLite.swift package")
print("Fresh SwiftPM resolution: only the local SQLite.swift package; no Git dependency downloads")
PY
