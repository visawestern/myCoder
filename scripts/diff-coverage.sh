#!/bin/bash
# Покрытие изменённых строк (книга улучшений, п. 6.5): прогон тестов с
# покрытием, llvm-cov export в lcov и сверка с git diff против базовой ветки.
# Измеряем коммит, поэтому исходники и тесты Swift в дереве должны совпадать с HEAD.
#
# Использование:
#   ./scripts/diff-coverage.sh                 # база origin/main
#   ./scripts/diff-coverage.sh <base-ref>      # своя база
#   THRESHOLD=90 ./scripts/diff-coverage.sh    # свой порог
#   SKIP_TESTS=1 ./scripts/diff-coverage.sh    # только профиль полного прогона этого скрипта для HEAD
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# SwiftPM компилирует рабочее дерево (включая локальные тесты), а diff
# сравнивает коммиты. Нельзя засчитать покрытие от правки вне проверяемого SHA.
verify_swift_checkout() {
    local target=$1 head index_hidden untracked ignored
    if ! head="$(git rev-parse --verify 'HEAD^{commit}')" || [ "$head" != "$target" ]; then
        echo "HEAD изменился при проверке входов Swift; запусти проверку заново" >&2
        return 1
    fi
    # git diff can ignore changed on-disk bytes under these index flags.
    # Refuse them instead of interpreting a silent diff as exact source proof.
    if ! index_hidden="$(git ls-files --cached -v -- '*.swift' | LC_ALL=C awk '/^[a-zS] / { print }')"; then
        echo "Не удалось проверить флаги индекса Git для Swift" >&2
        return 1
    fi
    if [ -n "$index_hidden" ]; then
        echo "В индексе Swift есть assume-unchanged/skip-worktree; отчёт по $target недостоверен" >&2
        return 1
    fi
    if ! git diff --quiet --no-ext-diff --no-textconv --no-renames "$target" -- '*.swift'; then
        echo "Файлы Swift не совпадают с коммитом $target или Git не смог их сверить" >&2
        return 1
    fi
    if ! untracked="$(git ls-files --others --exclude-standard -- '*.swift')"; then
        echo "Не удалось проверить неотслеживаемые файлы Swift" >&2
        return 1
    fi
    if [ -n "$untracked" ]; then
        echo "В рабочем дереве есть неотслеживаемые файлы Swift; отчёт по $target недостоверен" >&2
        return 1
    fi
    # SwiftPM scans target directories independently of Git's ignore
    # rules. In particular, an ignored extra test can change coverage
    # without showing up in git status. Generated .build sources live
    # outside these target roots. SQLite.swift declares one Swift target,
    # Sources/SQLite; SQLite3 is a system library, not a Swift/test target.
    if ! ignored="$(git ls-files --others --ignored --exclude-standard -- \
            ':(top,glob)myCoder/**/*.swift' ':(top,glob)Package*.swift' \
            ':(top,glob)vendor/SQLite.swift/Package@swift*.swift' \
            ':(top,glob)vendor/SQLite.swift/Sources/SQLite/**/*.swift')"; then
        echo "Не удалось проверить игнорируемые файлы Swift" >&2
        return 1
    fi
    if [ -n "$ignored" ]; then
        echo "В каталогах исходников или манифестов есть игнорируемые файлы Swift; отчёт по $target недостоверен" >&2
        return 1
    fi
}

# Reuse the exact source check for local acceptance without acquiring the
# coverage lock, invoking SwiftPM, or touching coverage artifacts.
if [ "${1:-}" = --verify-checkout ]; then
    if [ "$#" -ne 2 ]; then
        echo "Usage: scripts/diff-coverage.sh --verify-checkout <commit-sha>" >&2
        exit 2
    fi
    verify_swift_checkout "$2"
    exit $?
fi

BASE="${1:-origin/main}"
THRESHOLD="${THRESHOLD:-95}"

# Package.swift can prune targets for run-tests-only.sh. A pruned file can
# vanish from both LLVM formats, which is not evidence of full coverage.
# Refuse even when reusing artifacts, and even for an empty override.
if [ "${MYCODER_SCOPED_TEST_TARGET+x}" = x ]; then
    echo "Покрытие коммита требует полного графа SwiftPM; запусти без MYCODER_SCOPED_TEST_TARGET" >&2
    exit 1
fi

if ! TARGET="$(git rev-parse --verify 'HEAD^{commit}')"; then
    echo "Не удалось определить коммит для проверки покрытия" >&2
    exit 1
fi

# The SwiftPM artifacts and the two report intermediates belong to this
# checkout. Serialize full and reuse runs from the probe through the receipt.
# Git metadata is per worktree and isn't removed by a SwiftPM clean. Keep the
# descriptor in Bash; the advisory lock dies with the owning invocation.
lock_file="$(git rev-parse --git-path mycoder-diff-coverage.lock)" || exit 1
exec 9>>"$lock_file" || exit 1
python3 -B - 9>&9 <<'PY_LOCK' || exit 1
import errno
import fcntl
import sys

try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError as error:
    if error.errno in (errno.EACCES, errno.EAGAIN, errno.EWOULDBLOCK):
        sys.exit("В этой рабочей копии уже выполняется проверка покрытия; дождись её завершения.")
    sys.exit(f"Не удалось заблокировать отчёт покрытия: {error}")
PY_LOCK


verify_swift_checkout "$TARGET" || exit 1

# Swift may leave empty macOS preference files after clearing a test suite.
# Resolve the immutable pair and build one canonical patch before SwiftPM.
# A first publication compares against Git's empty tree instead of a merge base.
if [ "$BASE" = "4b825dc642cb6eb9a060e54bf8d69288fbee4904" ]; then
    diff_base="$BASE"
else
    if ! base_commit="$(git rev-parse --verify --end-of-options "$BASE^{commit}")"; then
        echo "Unable to resolve coverage base commit." >&2
        exit 1
    fi
    diff_base="$(git merge-base --all "$base_commit" "$TARGET")" || exit 1
    if ! [[ "$diff_base" =~ ^[0-9a-f]{40}$ ]]; then
        echo "Не удалось однозначно определить базу покрытия" >&2
        exit 1
    fi
fi
# Manifests are not instrumented by swift test. Verify the pinned SQLite
# sources before omitting them, even when no project lines are left.
python3 -B "$ROOT/scripts/verify_vendor_sqlite.py" >/dev/null || exit 1
plan_diff="$(mktemp "${TMPDIR:-/tmp}/mycoder-coverage-diff.XXXXXXXX")" || exit 1
receipt_tmp=
cleanup_diff() {
    rm -f -- "$plan_diff"
    if [ -n "$receipt_tmp" ]; then rm -f -- "$receipt_tmp"; fi
}
trap cleanup_diff EXIT
# Raw Git-patch format: attributes, text converters, ANSI escapes and altered
# path prefixes must not hide hunks from either the plan or the report.
git -c core.quotePath=false diff --unified=0 --inter-hunk-context=0 \
    --text --no-textconv --no-ext-diff --no-color --src-prefix=a/ --dst-prefix=b/ \
    "$diff_base" "$TARGET" -- '*.swift' \
    ':(top,exclude,literal)Package.swift' \
    ':(top,exclude,literal)vendor/SQLite.swift/Package.swift' \
    ':(top,exclude)vendor/SQLite.swift/Sources/SQLite/**' > "$plan_diff" || exit 1
added="$(python3 -B "$ROOT/scripts/diff_coverage.py" --count-added-lines --diff "$plan_diff")" || exit 1
if ! [[ "$added" =~ ^[0-9]+$ ]]; then
    echo "Некорректный результат проверки изменённых строк Swift" >&2
    exit 1
fi
verify_swift_checkout "$TARGET" || exit 1
if [ "$added" = "0" ]; then
    echo "Diff coverage N/A: no eligible added Swift lines."
    exit 0
fi
echo "━━━ git diff $diff_base $TARGET: $added added Swift lines"

# Reuse the registered-fixture sweep, without changing coverage flags or scope.
run_coverage_tests() (
    manifest=$(mktemp -d "${TMPDIR:-/tmp}/mc-coverage-defaults.XXXXXXXX") || exit 1
    trap 'rm -rf -- "$manifest"' EXIT
    test_status=0
    cleanup_status=0
    swift_test_env=("MYCODER_DEFAULTS_MANIFEST=$manifest")
    # Match the existing shard runner on the small GitHub-hosted ARM64 Mac.
    # Limit admissions, not discovered cases or their timeouts.
    if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ "${RUNNER_OS:-}" = "macOS" ] &&
       [ "${RUNNER_ARCH:-}" = "ARM64" ] && [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ]; then
        case "$(swift --version 2>/dev/null)" in
            "Apple Swift version 6.3.3 ("*)
                swift_test_env+=("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2")
                echo "━━━ macOS CI: не более 2 активных кейсов Swift Testing; состав прогона не меняется"
                ;;
        esac
    fi
    env "${swift_test_env[@]}" swift test --enable-code-coverage 9>&- || test_status=$?
    python3 -B "$ROOT/scripts/finish_test_defaults.py" "$manifest" || cleanup_status=$?
    if [ "$test_status" -ne 0 ]; then exit "$test_status"; fi
    exit "$cleanup_status"
)

# Query before testing; a zero exit from Swift is not sufficient evidence that
# it produced new coverage (for example, the run may have no selected tests).
coverage_path() {
    local path
    if ! path="$(swift test --show-codecov-path 2>/dev/null)" || [ -z "$path" ]; then
        echo "Не удалось определить путь к данным покрытия" >&2
        return 1
    fi
    printf '%s\n' "$path"
}

CODECOV_JSON="$(coverage_path)" || exit 1
verify_swift_checkout "$TARGET" || exit 1
CODECOV_DIR="$(dirname "$CODECOV_JSON")"
PROFDATA="$CODECOV_DIR/default.profdata"
BINARY="$(dirname "$CODECOV_DIR")/myCoderPackageTests.xctest/Contents/MacOS/myCoderPackageTests"
RECEIPT="$CODECOV_DIR/.mycoder-diff-coverage-receipt.json"
PROFILE_HELPER="$ROOT/scripts/diff_coverage_profile.py"
SKIP="${SKIP_TESTS:-0}"
if [ "$SKIP" != "1" ]; then
    before="$(python3 -B "$PROFILE_HELPER" identity "$PROFDATA")" || exit 1
    # An unsuccessful full run must not leave a prior receipt usable.
    rm -f -- "$RECEIPT" || exit 1
    echo "━━━ swift test --enable-code-coverage"
    run_coverage_tests || exit "$?"
    after_path="$(coverage_path)" || exit 1
    if [ "$after_path" != "$CODECOV_JSON" ]; then
        echo "Путь к профилю изменился во время тестов; запусти проверку заново" >&2
        exit 1
    fi
    after="$(python3 -B "$PROFILE_HELPER" identity "$PROFDATA")" || exit 1
    if [ "$before" = "$after" ] || [ "$after" = "missing" ]; then
        echo "Swift не записал новый профиль покрытия" >&2
        exit 1
    fi
fi
verify_swift_checkout "$TARGET" || exit 1

if [ ! -f "$PROFDATA" ] || [ ! -x "$BINARY" ]; then
    echo "нет данных покрытия: profdata=$PROFDATA binary=$BINARY"
    exit 1
fi
profile_receipt() {
    python3 -B "$PROFILE_HELPER" receipt "$ROOT" "$TARGET" "$PROFDATA" "$BINARY"
}

proof="$(profile_receipt)" || exit 1
if [ "$SKIP" = "1" ]; then
    if [ ! -f "$RECEIPT" ] || ! existing_proof="$(cat "$RECEIPT")" || [ "$existing_proof" != "$proof" ]; then
        echo "Профиль покрытия не подтверждён для $TARGET; запусти скрипт без SKIP_TESTS" >&2
        exit 1
    fi
fi

echo "━━━ llvm-cov export → $CODECOV_DIR/coverage.lcov"
xcrun llvm-cov export -instr-profile "$PROFDATA" "$BINARY" -format=lcov > "$CODECOV_DIR/coverage.lcov" || exit 1

cp "$plan_diff" "$CODECOV_DIR/change.diff" || exit 1

verify_swift_checkout "$TARGET" || exit 1

report_status=0
report="$(python3 "$ROOT/scripts/diff_coverage.py" \
    --lcov "$CODECOV_DIR/coverage.lcov" \
    --diff "$plan_diff" \
    --root "$ROOT" \
    --llvm-binary "$BINARY" \
    --llvm-profile "$PROFDATA" \
    --threshold "$THRESHOLD")" || report_status=$?

# Don't emit a percentage if another build replaced either artifact while
# LLVM and the verifier were reading it. A valid low score can still be
# reused against a different base; an invalid report cannot.
verify_swift_checkout "$TARGET" || exit 1
if ! current_proof="$(profile_receipt)" || [ "$proof" != "$current_proof" ]; then
    echo "Профиль или тестовый исполняемый файл изменился во время проверки" >&2
    exit 1
fi
if [ "$SKIP" != "1" ] && [ "$report_status" -le 1 ]; then
    receipt_tmp="$(mktemp "$CODECOV_DIR/.mycoder-coverage.XXXXXXXX")" || exit 1
    printf '%s\n' "$proof" > "$receipt_tmp" && mv -f -- "$receipt_tmp" "$RECEIPT" || exit 1
fi
if [ -n "$report" ]; then printf '%s\n' "$report"; fi
exit "$report_status"
