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
    dependencies: [
        "MyCoderCore", "MyCoderStorage", "MyCoderServices", "MyCoderTestSupport", "MyCoderUI",
        .product(name: "SQLite", package: "SQLite.swift"),
    ],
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
# Keep normal AppKit bundle identity while preserving the subprocess's
# explicitly isolated HOME. Do not use LaunchServices to relaunch the helper
# with a different inherited environment; the real focus assertion is below.
bundle="$scratch/NativeWorkspaceWindowQA.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$binary_dir/NativeWorkspaceWindowQA" "$bundle/Contents/MacOS/"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>NativeWorkspaceWindowQA</string>
    <key>CFBundleIdentifier</key>
    <string>com.mycoder.qa.native-workspace</string>
    <key>CFBundleName</key>
    <string>myCoder isolated workspace QA</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
PLIST
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
python3 - "$bundle/Contents/MacOS/NativeWorkspaceWindowQA" <<'PY'
import os
import signal
import subprocess
import sys

mount_proof = "PASS: two ordinary WindowGroup scenes; exact registered dispatch and close; isolated same-ID work"
persistence_proof = "PASS: each mounted window renamed only its own same-ID chat in reopened SQLite files"
focus_proof = "PASS: actual NSApp.keyWindow followed both workspace windows"
focus_blocked = "FAIL: native key-window focus unverified: hosted app was neither active nor frontmost"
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
    lines = output.splitlines()
    if (lines.count(mount_proof) == 1 and lines.count(persistence_proof) == 1
            and focus_blocked in lines and focus_proof not in lines):
        print("::warning title=Native workspace focus unverified::Actual scenes, registered dispatch, close and persisted renames passed; foreground key-window focus did not.")
    if child.returncode:
        sys.exit(child.returncode)
    if any(lines.count(proof) != 1 for proof in (mount_proof, persistence_proof, focus_proof)) or focus_blocked in lines:
        sys.exit("Native Workspace Scene fixture exited without all three independent proofs")
PY
