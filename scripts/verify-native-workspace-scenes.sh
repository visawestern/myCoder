#!/bin/bash
# A deliberately opt-in native acceptance for the production workspace root.
# The fixture is not compiled into the app or executed on a user machine.
set -euo pipefail

if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_OS:-}" != macOS ||
      "${RUNNER_ENVIRONMENT:-}" != github-hosted || -z "${RUNNER_TEMP:-}" ]]; then
    echo "Native Workspace Scene test requires a disposable GitHub-hosted macOS runner." >&2
    exit 2
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${RUNNER_TEMP%/}/mycoder-scenes.XXXXXXXX")
cleanup() {
    if ! rm -rf -- "$scratch"; then
        echo "Unable to remove hosted QA scratch; the runner will discard it." >&2
    fi
}
trap cleanup EXIT
mkdir -p "$scratch/source/NativeWorkspaceWindowQA" "$scratch/home" "$scratch/cache" "$scratch/config" "$scratch/tmp"
for source in Package.swift myCoder vendor; do cp -R "$ROOT/$source" "$scratch/source/"; done
cp "$ROOT/scripts/fixtures/NativeWorkspaceWindowQA.swift" "$scratch/source/NativeWorkspaceWindowQA/"
cat >> "$scratch/source/Package.swift" <<'SWIFT'

package.targets.append(.executableTarget(
    name: "NativeWorkspaceWindowQA",
    dependencies: ["MyCoderCore", "MyCoderStorage", "MyCoderServices", "MyCoderTestSupport", "MyCoderUI"],
    path: "NativeWorkspaceWindowQA"
))
package.products.append(.executable(name: "NativeWorkspaceWindowQA", targets: ["NativeWorkspaceWindowQA"]))
SWIFT

export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" MYCODER_QA_ISOLATED_HOME="$scratch/home"
export TMPDIR="$scratch/tmp" XDG_CACHE_HOME="$scratch/cache" XDG_CONFIG_HOME="$scratch/config"
export MIMO_TEST_MODE=1 GIT_ALLOW_PROTOCOL=''
unset MYCODER_SCOPED_TEST_TARGET
cd "$scratch/source"
swift build --disable-sandbox --product NativeWorkspaceWindowQA --scratch-path "$scratch/build"
binary_dir=$(swift build --disable-sandbox --scratch-path "$scratch/build" --show-bin-path)
python3 - "$binary_dir/NativeWorkspaceWindowQA" <<'PY'
import os
import signal
import subprocess
import sys

proof = "PASS: two ordinary WindowGroup scenes; exact focus and close; isolated same-ID work"
with subprocess.Popen([sys.argv[1]], start_new_session=True,
                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                      text=True) as child:
    try:
        output, _ = child.communicate(timeout=45)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        output, _ = child.communicate()
        print(output, end="")
        sys.exit("Native Workspace Scene fixture did not finish within 45 seconds")
    print(output, end="")
    if child.returncode:
        sys.exit(child.returncode)
    if output.splitlines().count(proof) != 1:
        sys.exit("Native Workspace Scene fixture exited without its complete proof")
PY
