#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# build-app.sh — Build myCoder.app with explicit semantic-version bumping.
#
# Build is build-only: tests never run unless `--with-tests` is passed.
# `--skip-tests` is accepted as a no-op for backward compatibility.
# --incremental uses a separate x86_64 Swift cache and the same job setting.
# A release bump is explicit: ./build-app.sh --bump [patch|minor|major].
# The selected release operation increments the marketing version once and
# increments CFBundleVersion once. There is no hidden/double bump.
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE

APP_NAME="myCoder"
APP_BUNDLE="myCoder.app"
if [ "${MYCODER_VERIFY_BUILD:-0}" = 1 ]; then
    APP_BUNDLE=".build/myCoder-verify.app"
fi
BUILD_DIR=".build/release"
RELEASE_SCRATCH_DIR="$SCRIPT_DIR/.build"
RESOURCES_DIR="myCoder/Resources"
INFO_PLIST="$RESOURCES_DIR/Info.plist"

RUN_TESTS=0
BUMP_KIND=""
PARALLEL=0
UNIVERSAL=0
INCREMENTAL=0

while (($# > 0)); do
    case "$1" in
        --skip-tests)
            # Backward compatibility: tests are already skipped by default.
            echo "━━━ (--skip-tests is a no-op: the build does not run tests)"
            shift
            ;;
        --with-tests)
            RUN_TESTS=1
            shift
            ;;
        --no-bump)
            BUMP_KIND=""
            shift
            ;;
        --bump)
            BUMP_KIND="patch"
            shift
            if (($# > 0)) && [[ "$1" != --* ]]; then
                case "$1" in
                    major|minor|patch) BUMP_KIND="$1"; shift ;;
                    *) echo "Unknown bump kind: $1 (use major, minor, or patch)"; exit 2 ;;
                esac
            fi
            ;;
        --bump=major|--bump=minor|--bump=patch)
            BUMP_KIND="${1#*=}"
            shift
            ;;
        --parallel)
            PARALLEL=1
            shift
            ;;
        --incremental)
            INCREMENTAL=1
            shift
            ;;
        --x86-only)
            # Дефолт сборки: только x86_64 (быстро). Флаг оставлен для
            # совместимости — он просто подтверждает дефолт.
            UNIVERSAL=0
            shift
            ;;
        --universal)
            # Полная универсальная сборка: x86_64 + arm64 с lipo-мерджем.
            UNIVERSAL=1
            shift
            ;;
        *)
            echo "Unknown option: $1"
            exit 2
            ;;
    esac
done

if [ "$INCREMENTAL" -eq 1 ] && { [ "$PARALLEL" -eq 1 ] || [ "$UNIVERSAL" -eq 1 ]; }; then
    echo "━━━ ❌ --incremental cannot be combined with --parallel or --universal." >&2
    exit 2
fi

# An explicit job count must be a positive decimal integer. An empty
# override keeps the profile default; invalid values never start Swift.
if [[ -n "${MYCODER_BUILD_JOBS:-}" ]] &&
    { [[ ! "$MYCODER_BUILD_JOBS" =~ ^[0-9]+$ ]] || [[ "$MYCODER_BUILD_JOBS" != *[1-9]* ]]; }; then
    echo "━━━ ❌ MYCODER_BUILD_JOBS must be a positive integer." >&2
    exit 2
fi

# ── Platform/toolchain preflight ─────────────────────────────
if [ "$(uname -s)" != "Darwin" ]; then
    echo "━━━ ❌ myCoder build requires macOS (SwiftUI/AppKit/WebKit)."
    echo "━━━    Current platform: $(uname -s). Run this script on a macOS runner."
    exit 3
fi
if [ ! -x /usr/libexec/PlistBuddy ] || ! command -v swift >/dev/null 2>&1 || ! command -v xcodebuild >/dev/null 2>&1; then
    echo "━━━ ❌ myCoder build requires Xcode command-line tools and Swift on macOS."
    echo "━━━    Install/select Xcode, then re-run ./build-app.sh."
    exit 3
fi

# Enforced Coding Standards: the build fails on any NEW standards violation.
# Legacy debt is recorded in scripts/lint-baseline.json and may only shrink.
# The linter is a Swift executable in this package (myCoder/Lint), so the
# standards live in the same language and test suite as the app itself.
# See docs/CODING_STANDARDS.md for the rules and the ratchet policy.
run_release_lint() {
    # An explicit build budget also caps a cold SwiftPM linter compilation.
    # Keep the historical default when the caller did not specify a budget.
    if [ -n "${MYCODER_BUILD_JOBS:-}" ]; then
        swift run --jobs "$MYCODER_BUILD_JOBS" --disable-sandbox mycoder-lint
    else
        swift run --disable-sandbox mycoder-lint
    fi
}
if ! run_release_lint; then
    echo "━━━ ❌ Coding-standards lint failed — fix the violations above first."
    exit 1
fi

# ── Version metadata ─────────────────────────────────────────
SHORT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST" 2>/dev/null || echo "0.1.0")
BUILD_NUM=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST" 2>/dev/null || echo "0")
echo "━━━ Current: v$SHORT_VER (build $BUILD_NUM)"

# Normalize and bump one semantic version component only when explicitly asked.
version_parts=(${SHORT_VER//./ })
MAJOR="${version_parts[0]:-0}"
MINOR="${version_parts[1]:-0}"
PATCH="${version_parts[2]:-0}"
if ! [[ "$MAJOR" =~ ^[0-9]+$ && "$MINOR" =~ ^[0-9]+$ && "$PATCH" =~ ^[0-9]+$ ]]; then
    echo "━━━ ❌ Invalid semantic version in $INFO_PLIST: $SHORT_VER"
    exit 2
fi
if ! [[ "$BUILD_NUM" =~ ^[0-9]+$ ]]; then
    echo "━━━ ❌ Invalid numeric build number in $INFO_PLIST: $BUILD_NUM"
    exit 2
fi

if [ -n "$BUMP_KIND" ]; then
    case "$BUMP_KIND" in
        major) NEW_SHORT="$((MAJOR + 1)).0.0" ;;
        minor) NEW_SHORT="${MAJOR}.$((MINOR + 1)).0" ;;
        patch) NEW_SHORT="${MAJOR}.${MINOR}.$((PATCH + 1))" ;;
    esac
    NEW_BUILD=$((BUILD_NUM + 1))
    # The source version is published with the ready bundle, never on a
    # failed build, package or signature.
    echo "━━━ Release bump ($BUMP_KIND): v$SHORT_VER → v$NEW_SHORT; build $BUILD_NUM → $NEW_BUILD (applied when the app is ready)"
else
    NEW_SHORT="$SHORT_VER"
    NEW_BUILD="$BUILD_NUM"
    echo "━━━ No version bump (use --bump [patch|minor|major] for a release)"
fi

# SwiftPM compiles the package manifest inside its own nested sandbox. Some
# CI/agent shells cannot nest it (`sandbox_apply: Operation not permitted`),
# so an opt-in flag keeps the release build reproducible there. This disables
# only SwiftPM's manifest sandbox, never the outer environment's isolation.
DISABLE_SPM_SANDBOX=""
if [ "${MYCODER_DISABLE_SPM_SANDBOX:-0}" = "1" ]; then
    DISABLE_SPM_SANDBOX="--disable-sandbox"
    echo "    (SwiftPM manifest sandbox disabled by request)"
fi

# ── Automatic tests (opt-in; never part of a normal build) ───
if [ "$RUN_TESTS" -eq 1 ]; then
    echo "━━━ Running automatic tests (--with-tests)…"
    if "$SCRIPT_DIR/scripts/run-tests-only.sh"; then
        echo "━━━ Automatic tests passed."
    else
        echo "━━━ ❌ Automatic tests failed (explicit --with-tests)."
        exit 1
    fi
else
    echo "━━━ Skipping tests (build-only; use --with-tests to run automatic tests)"
fi

# ── Build release (default: x86_64 only; --universal adds arm64) ──
if [ "$UNIVERSAL" -eq 1 ]; then
    echo "━━━ Building release (universal: x86_64 + arm64)…"
else
    echo "━━━ Building release (x86_64 only; use --universal for both archs)…"
fi
if [ "$PARALLEL" -eq 1 ]; then
    # Явный запрос количества потоков (например, MYCODER_BUILD_JOBS=14)
    # важнее числа ядер: на машине с большим CPU сборка иначе забирает всё.
    CORES="${MYCODER_BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
    OPT_FLAG="-O"
    echo "    (parallel: $CORES jobs, -O optimization)"
else
    CORES="${MYCODER_BUILD_JOBS:-16}"
    OPT_FLAG="-Onone"
    echo "    (incremental: $CORES jobs, -Onone)"
fi

if [ "$INCREMENTAL" -eq 1 ]; then
    RELEASE_SCRATCH_DIR="$RELEASE_SCRATCH_DIR/incremental-release-x86_64"
    echo "    (experimental incremental Swift compilation; isolated release cache)"
fi

build_release_for() {
    local triple="$1"
    shift
    if [ "$INCREMENTAL" -eq 1 ]; then
        set -- --scratch-path "$RELEASE_SCRATCH_DIR"
    fi
    echo "━━━ Building $triple ..."
    # A stable SwiftPM build directory per architecture keeps the dependency
    # graph intact. Always let SwiftPM validate changed inputs and importers.
    # The manifest applies -incremental only to app target compilation.
    # SwiftPM's --jobs controls parallel work; disable multi-primary batches
    # and backend threading to avoid conflicting batch-mode thread flags.
    if ! MYCODER_INCREMENTAL_RELEASE=1 swift build -c release --product "$APP_NAME" --triple "$triple" \
        --jobs "$CORES" $DISABLE_SPM_SANDBOX \
        -Xswiftc -no-whole-module-optimization -Xswiftc "$OPT_FLAG" \
        -Xswiftc -disable-batch-mode -Xswiftc -num-threads -Xswiftc 0 "$@"; then
        echo ""
        echo "━━━ ❌ BUILD FAILED for $triple. Full compiler output is above (not truncated)."
        echo "━━━    Fix the errors and re-run ./build-app.sh"
        exit 1
    fi
}

if [ "$UNIVERSAL" -eq 1 ]; then
    ARCH_TRIPLES=("x86_64-apple-macosx" "arm64-apple-macosx")
    echo "━━━ universal mode: x86_64 + arm64"
else
    ARCH_TRIPLES=("x86_64-apple-macosx")
    echo "━━━ x86-only mode (default): arm64 slice disabled"
fi
for triple in "${ARCH_TRIPLES[@]}"; do
    build_release_for "$triple"
done
ARCH_BUILD_DIR="$RELEASE_SCRATCH_DIR/${ARCH_TRIPLES[0]}/release"
if [ "$INCREMENTAL" -eq 1 ]; then
    # Keep the staging binary in the same cache as the executable and resources.
    BUILD_DIR="$ARCH_BUILD_DIR"
fi

INTEL_BIN="$RELEASE_SCRATCH_DIR/x86_64-apple-macosx/release/$APP_NAME"
ARM_BIN="$RELEASE_SCRATCH_DIR/arm64-apple-macosx/release/$APP_NAME"

# ── Package and sign ─────────────────────────────────────────

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development:/{print $2; exit}')
fi
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application:/{print $2; exit}')
fi

# Packaging has separate inputs from compilation. Do not replace or re-sign
# the app if the slices, resources, identity and installed output still match.
STAMP="$ARCH_BUILD_DIR/$(basename "$APP_BUNDLE").sha256"
INPUTS=("$INTEL_BIN" "$INFO_PLIST")
if [ "$UNIVERSAL" -eq 1 ]; then INPUTS+=("$ARM_BIN"); fi
INPUTS+=("$SCRIPT_DIR/scripts/mycoder-ssh-rollback.sh")
if [ -f "$RESOURCES_DIR/AppIcon.icns" ]; then INPUTS+=("$RESOURCES_DIR/AppIcon.icns"); fi
shopt -s nullglob
INPUTS+=("$ARCH_BUILD_DIR"/*.bundle)
shopt -u nullglob
package_hash() {
    python3 "$SCRIPT_DIR/scripts/bundle_digest.py" "$SIGN_IDENTITY" "$@"
}
input_hash() {
    package_hash "${INPUTS[@]}" "$SCRIPT_DIR/build-app.sh" "$SCRIPT_DIR/scripts/bundle_digest.py" \
        "$SCRIPT_DIR/scripts/publish_app_bundle.py"
}
UNIVERSAL_BIN="$BUILD_DIR/myCoder-universal"
if [ "$UNIVERSAL" -eq 0 ]; then
    # Один слайс: lipo не нужен, но имя оставляем то же, чтобы упаковка ниже
    # не знала о режиме сборки.
    cp "$INTEL_BIN" "$UNIVERSAL_BIN"
else
    # ── Merge into a universal binary ────────────────────────
    echo "━━━ Merging universal binary (x86_64 + arm64)…"
    if [ ! -f "$INTEL_BIN" ] || [ ! -f "$ARM_BIN" ]; then
        echo "━━━ ❌ Missing architecture binaries: $INTEL_BIN or $ARM_BIN"
        echo "━━━    Re-run ./build-app.sh after fixing the failed architecture build."
        exit 1
    fi

    if ! lipo -create "$INTEL_BIN" "$ARM_BIN" -output "$UNIVERSAL_BIN"; then
        echo "━━━ ❌ lipo merge failed."
        exit 1
    fi
fi

# Confirm that the packaged binary matches the selected build profile.
if ! BIN_ARCHS="$(lipo -archs "$UNIVERSAL_BIN")"; then
    echo "━━━ ❌ Could not read architectures in $UNIVERSAL_BIN." >&2
    exit 1
fi
if [ "$UNIVERSAL" -eq 0 ]; then
    EXPECTED_ARCHS="x86_64"
    EXPECTED_ARCHS_RE='^[[:blank:]]*x86_64[[:blank:]]*$'
    BINARY_KIND="Single-arch"
else
    EXPECTED_ARCHS="x86_64 + arm64"
    EXPECTED_ARCHS_RE='^[[:blank:]]*(x86_64[[:blank:]]+arm64|arm64[[:blank:]]+x86_64)[[:blank:]]*$'
    BINARY_KIND="Universal"
fi
if ! [[ "$BIN_ARCHS" =~ $EXPECTED_ARCHS_RE ]]; then
    echo "━━━ ❌ Expected binary architectures: $EXPECTED_ARCHS; found: ${BIN_ARCHS:-none}." >&2
    exit 1
fi
echo "━━━ ✅ $BINARY_KIND binary: $BIN_ARCHS"

if [ -z "$BUMP_KIND" ]; then
    INPUT_HASH="$(input_hash)"
    if [ -f "$STAMP" ] && [ -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" ]; then
        OUTPUT_HASH="$(package_hash "$APP_BUNDLE")"
        if [ "$(cat "$STAMP")" = "$INPUT_HASH $OUTPUT_HASH" ]; then
            echo "━━━ App unchanged, keeping $APP_BUNDLE"
            exit 0
        fi
    fi
fi
# Assemble next to the destination, but leave the working app/version/stamp
# alone until copying, signing and digesting the new bundle have succeeded.
STAGE="$(mktemp -d "$(dirname "$APP_BUNDLE")/.mycoder-package.XXXXXX")"
# Pin the exact mktemp directory, not just its path, before any cleanup.
package_stage_identity() {
    python3 -I -S -c 'import os, stat, sys
s = os.lstat(sys.argv[1])
if not stat.S_ISDIR(s.st_mode): raise SystemExit(1)
print(f"{s.st_dev}:{s.st_ino}")' "$1"
}
STAGE_ID="$(package_stage_identity "$STAGE")"
NEXT_BUNDLE="$STAGE/$(basename "$APP_BUNDLE")"
PUBLISHED=0
retry_stage_finder_residue() {
    # A Finder-created .DS_Store can race rm's final directory removal.
    # Retry only that regular file and an empty rmdir, relative to pinned
    # directory descriptors. Never recursively remove a second tree.
    python3 -I -S -c 'import errno, os, stat, sys, time
stage, identity = sys.argv[1:]
expected = tuple(map(int, identity.split(":")))
parent, name = os.path.split(stage)
flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
parentfd = os.open(parent or ".", flags)
try:
    for _ in range(3):
        try: current = os.stat(name, dir_fd=parentfd, follow_symlinks=False)
        except FileNotFoundError: raise SystemExit(0)
        if not stat.S_ISDIR(current.st_mode) or (current.st_dev, current.st_ino) != expected:
            raise SystemExit(1)
        fd = os.open(name, flags, dir_fd=parentfd)
        try:
            item = os.fstat(fd)
            if (item.st_dev, item.st_ino) != expected or set(os.listdir(fd)) - {".DS_Store"}:
                raise SystemExit(1)
            try: marker = os.stat(".DS_Store", dir_fd=fd, follow_symlinks=False)
            except FileNotFoundError: pass
            else:
                if not stat.S_ISREG(marker.st_mode) or marker.st_nlink != 1:
                    raise SystemExit(1)
                try: os.unlink(".DS_Store", dir_fd=fd)
                except FileNotFoundError: pass
        finally: os.close(fd)
        try:
            current = os.stat(name, dir_fd=parentfd, follow_symlinks=False)
            if not stat.S_ISDIR(current.st_mode) or (current.st_dev, current.st_ino) != expected:
                raise SystemExit(1)
            os.rmdir(name, dir_fd=parentfd)
            raise SystemExit(0)
        except FileNotFoundError: raise SystemExit(0)
        except OSError as error:
            if error.errno not in (errno.ENOTEMPTY, errno.EEXIST): raise
        time.sleep(0.03)
finally: os.close(parentfd)
raise SystemExit(1)' "$STAGE" "$STAGE_ID"
}
finish_package() {
    local original_status=$? current_id cleanup_error
    trap - EXIT
    if [ "$PUBLISHED" -eq 0 ] && { [ -e "$STAGE/previous.app" ] || [ -L "$STAGE/previous.app" ]; }; then
        echo "━━━ Previous app preserved at $STAGE/previous.app" >&2
    elif [ -e "$STAGE" ] || [ -L "$STAGE" ]; then
        if ! current_id="$(package_stage_identity "$STAGE" 2>/dev/null)" || [ "$current_id" != "$STAGE_ID" ]; then
            echo "━━━ ⚠️ Temporary package stage identity changed; preserved at $STAGE" >&2
        elif ! cleanup_error="$(rm -rf -- "$STAGE" 2>&1)"; then
            if retry_stage_finder_residue; then
                echo "━━━ Temporary package stage cleanup retried successfully."
            else
                printf '━━━ ⚠️ Temporary package stage cleanup incomplete; preserved at %s\n%s\n' "$STAGE" "$cleanup_error" >&2
            fi
        fi
    fi
    # A cleanup race must never turn a committed release into a failed exit,
    # nor hide the original compilation, publication or cancellation failure.
    exit "$original_status"
}
trap finish_package EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "━━━ Assembling ${APP_BUNDLE}…"
mkdir -p "$NEXT_BUNDLE/Contents/MacOS" "$NEXT_BUNDLE/Contents/Resources"

cp "$UNIVERSAL_BIN" "$NEXT_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$NEXT_BUNDLE/Contents/MacOS/$APP_NAME"
NEXT_PLIST="$NEXT_BUNDLE/Contents/Info.plist"
cp -p "$INFO_PLIST" "$NEXT_PLIST"
if [ -n "$BUMP_KIND" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NEW_SHORT" "$NEXT_PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEW_BUILD" "$NEXT_PLIST"
    # The digest includes each root's basename; both plist files are Info.plist.
    INPUTS[1]="$NEXT_PLIST"
    INPUT_HASH="$(input_hash)"
    cp -p "$NEXT_PLIST" "$STAGE/version.plist"
fi
if [ -f "$RESOURCES_DIR/AppIcon.icns" ]; then
    cp "$RESOURCES_DIR/AppIcon.icns" "$NEXT_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cp "$SCRIPT_DIR/scripts/mycoder-ssh-rollback.sh" "$NEXT_BUNDLE/Contents/Resources/"

echo "━━━ Copying resource bundles…"
shopt -s nullglob
copied=0
for b in "$ARCH_BUILD_DIR"/*.bundle; do
    cp -R "$b" "$NEXT_BUNDLE/Contents/Resources/"
    echo "    + $(basename "$b")"
    copied=$((copied + 1))
done
shopt -u nullglob
if [ "$copied" -eq 0 ]; then
    echo "    (no SPM resource bundles found — catalogs may not load)"
fi

# ── Code signing ──────────────────────────────────────────────
# A fresh unsigned bundle triggers Gatekeeper/XProtect on every launch.
# Use CODESIGN_IDENTITY if set; otherwise try an Apple Development identity,
# then a Developer ID Application identity. Without an identity, skip signing.
if [ -n "$SIGN_IDENTITY" ]; then
    echo "━━━ Signing with: $SIGN_IDENTITY"
    if ! codesign --force --deep --sign "$SIGN_IDENTITY" "$NEXT_BUNDLE"; then
        echo "━━━ ❌ Signing failed; the previous app was not replaced." >&2
        exit 1
    fi
    if ! codesign --verify --deep --strict "$NEXT_BUNDLE"; then
        echo "━━━ ❌ Signature verification failed; the previous app was not replaced." >&2
        exit 1
    fi
    echo "━━━ ✅ Signature verified"
else
    echo "━━━ ⚠️  No code-signing identity found; macOS may re-check the app on launch"
fi

OUTPUT_HASH="$(package_hash "$NEXT_BUNDLE")"
printf '%s %s\n' "$INPUT_HASH" "$OUTPUT_HASH" > "$STAGE/stamp"
BIN_SIZE=$(stat -f "%z" "$UNIVERSAL_BIN" 2>/dev/null || stat --format="%s" "$UNIVERSAL_BIN" 2>/dev/null || echo "0")
[[ "$BIN_SIZE" =~ ^[0-9]+$ ]] || BIN_SIZE=0
set -- "$NEXT_BUNDLE" "$APP_BUNDLE" "$STAGE/stamp" "$STAMP"
if [ -n "$BUMP_KIND" ]; then
    set -- "$@" "$STAGE/version.plist" "$INFO_PLIST"
fi
# Wait on a tracked publisher so TERM sent only to this shell reaches it.
# An interrupted wait is not the publisher's exit status; reap it before
# the EXIT trap is allowed to clean up the previous or staged app.
PUBLISH_PID=
PUBLISH_CANCEL=0
cancel_publish() {
    [ "$PUBLISH_CANCEL" -eq 0 ] || return 0
    PUBLISH_CANCEL="$1"
    if [ -n "$PUBLISH_PID" ]; then
        kill -TERM "$PUBLISH_PID" 2>/dev/null || :
    fi
}
trap 'cancel_publish 130' INT
trap 'cancel_publish 143' TERM
[ "$PUBLISH_CANCEL" -eq 0 ] || exit "$PUBLISH_CANCEL"
python3 "$SCRIPT_DIR/scripts/publish_app_bundle.py" "$@" &
PUBLISH_PID=$!
if [ "$PUBLISH_CANCEL" -ne 0 ]; then
    kill -TERM "$PUBLISH_PID" 2>/dev/null || :
fi
publish_status=0
wait "$PUBLISH_PID" || publish_status=$?
if [ "$PUBLISH_CANCEL" -ne 0 ] && [ "$publish_status" -ge 128 ]; then
    trap '' INT TERM
    publish_status=0
    wait "$PUBLISH_PID" || publish_status=$?
fi
PUBLISH_PID=
if [ "$publish_status" -ne 0 ]; then
    [ "$PUBLISH_CANCEL" -eq 0 ] || exit "$PUBLISH_CANCEL"
    exit "$publish_status"
fi
PUBLISHED=1
if [ -n "$BUMP_KIND" ]; then
    echo "━━━ Version set: v$NEW_SHORT (build $NEW_BUILD)"
fi

echo "━━━ ✅ Built v$NEW_SHORT (build $NEW_BUILD) — $((BIN_SIZE / 1024)) KB (archs: $BIN_ARCHS)"
echo "━━━ App: $SCRIPT_DIR/$APP_BUNDLE"
echo "━━━ Run: open '$APP_BUNDLE'"
