#!/bin/bash
# Local macOS acceptance of one clean commit against its first parent.
# ./scripts/local-ci.sh --plan  # inspect without compiling or running tests
# ./scripts/local-ci.sh         # run from the checked-out revision, no Actions
# Logs and the coverage decision are kept per SHA, outside the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    ""|--plan) ;;
    *) echo "Usage: scripts/local-ci.sh [--plan]" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || exit 2
target=$(git rev-parse --verify 'HEAD^{commit}')
base=$(git rev-parse --verify 'HEAD^1^{commit}')
changed=$(git diff --no-renames --name-only "$base" "$target" -- '*.swift')
printf '%s -> %s\n' "$base" "$target"
if [[ -n "$changed" ]]; then
    echo "Swift changed. Eligible added lines require diff coverage >= 95%."
else
    echo "No Swift changes. Diff coverage not applicable."
fi
if [[ "${1:-}" == --plan ]]; then
    echo 'artifacts, planner, docs, offline resolution, build, lint, native acceptance, parallel tests, diff coverage'
    exit 0
fi

verify_tree() {
    local head dirty
    head=$(git rev-parse --verify HEAD) || return 1
    dirty=$(git status --porcelain --untracked-files=all) || return 1
    if [[ "$head" != "$target" || -n "$dirty" ]]; then
        echo 'A clean, unchanged checkout is required to attest this SHA.' >&2
        return 1
    fi
    # An ignored Swift input can change a build while git status stays clean.
    GIT_OPTIONAL_LOCKS=0 ./scripts/diff-coverage.sh --verify-checkout "$target"
}
verify_tree
[[ $(uname -s) == Darwin ]] || { echo 'Native macOS runner required.' >&2; exit 1; }
# Local CI reuses its own build, not a private native-series attempt.
unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE SKIP_TESTS SKIP_BUILD MYCODER_NATIVE_SERIES_ATTEMPT
export PYTHONDONTWRITEBYTECODE=1
root="$HOME/Library/Logs/myCoder/local-ci/$target"
mkdir -p "$root"
out=$(mktemp -d "$root/run.XXXXXXXX")
echo "Local reports: $out"
printf '%s -> %s\n' "$base" "$target" > "$out/diff-coverage.txt"
failed=0

# The runner prints the verified summary while holding its report lock.
# Archive that invocation's stdout, not the canonical path another run can replace.
archive_parallel_summary() {
    local temporary="$out/parallel-summary.txt.tmp"
    if LC_ALL=C awk '
        /^Порций: / { starts++ }
        starts { report[++size] = $0 }
        END {
            if (starts != 1 || size < 6 ||
                report[1] !~ /^Порций: [1-9][0-9]*, не взято: 0, общее время [1-9][0-9]* с$/ ||
                report[2] !~ /^Загрузка процессов: / ||
                report[3] != "Упавших и зависших нет." || report[4] != "" ||
                report[5] != "Самые долгие порции (с, номер, тестов):") exit 1
            split(report[1], header, " ")
            portions = header[2] + 0
            shown = portions < 8 ? portions : 8
            for (i = 6; i < 6 + shown; i++) {
                if (report[i] !~ /^ +[0-9]+ с  порция [0-9][0-9][0-9][0-9]  [(][1-9][0-9]* тестов[)]$/)
                    exit 1
                split(report[i], row, " ")
                id = row[4] + 0
                if (id < 1 || id > portions || seen[id]++) exit 1
            }
            if (report[6 + shown] != "Самые медленные тесты (у @MainActor-тестов время включает очередь к главному потоку процесса):")
                exit 1
            for (i = 1; i <= size; i++) print report[i]
        }
    ' "$out/parallel.log" > "$temporary" &&
       mv -- "$temporary" "$out/parallel-summary.txt"; then
        return 0
    fi
    echo "Missing or incomplete summary from this parallel test run." >&2
    return 1
}

stage() {
    local name=$1
    shift
    echo "Running $name"
    if "$@" >"$out/$name.log" 2>&1 &&
       { [[ "$name" != build ]] || ! grep -Eq 'warning:|error:' "$out/build.log"; } &&
       { [[ "$name" != parallel ]] || archive_parallel_summary; }; then
        if [[ "$name" == coverage && $(<"$out/coverage.log") == "Diff coverage N/A: no eligible added Swift lines." ]]; then
            echo "coverage N/A" >> "$out/stages.txt"
        else
            echo "$name PASS" >> "$out/stages.txt"
        fi
    else
        echo "$name FAIL" | tee -a "$out/stages.txt" >&2
        tail -n 12 "$out/$name.log" >&2
        failed=1
    fi
}
stage artifacts python3 scripts/check_repo_artifacts.py "$target"
for script in verify_vendor_sqlite test_verify_offline_swiftpm test_ci_commits test_try_question_changes \
              test_diff_coverage test_build_app_preflight test_parallel_scratch_isolation test_parallel_summary \
              test_native_acceptance_report test_local_ci test_repo_artifacts test_project_facts; do
    stage "$script" python3 "scripts/$script.py"
done
stage facts python3 scripts/gen_project_facts.py --check
stage offline ./scripts/verify-offline-swiftpm.sh
stage toolchain swift --version
verify_tree
stage build swift build --disable-sandbox --build-tests
verify_tree
stage lint swift run --disable-sandbox mycoder-lint
stage ratchet python3 scripts/lint_ratchet.py --check
if grep -qx 'build PASS' "$out/stages.txt"; then
    stage native python3 scripts/local_native_gate.py "$out"
    stage parallel env SKIP_BUILD=1 ./scripts/test-parallel.sh
fi
verify_tree
if [[ -n "$changed" ]]; then
    if python3 scripts/try_question_changes.py "$base" >"$out/try-question.json"; then
        stage changed-lint swift run --disable-sandbox mycoder-lint --check-try-question-diff "$out/try-question.json"
    else
        echo 'changed-lint FAIL' >> "$out/stages.txt"
        failed=1
    fi
    if [[ "$failed" == 0 ]]; then
        stage coverage env THRESHOLD=95 ./scripts/diff-coverage.sh "$base"
        cat "$out/coverage.log" >>"$out/diff-coverage.txt"
    else
        echo 'coverage NOT RUN' >> "$out/stages.txt"
        echo 'Coverage not run: an earlier required local check failed; no coverage was measured.' |
            tee -a "$out/diff-coverage.txt" >&2
    fi
else
    echo 'No Swift changes. Diff coverage not applicable.' >> "$out/diff-coverage.txt"
fi
verify_tree
if [[ "$failed" != 0 ]]; then
    echo "FAILED $target" | tee "$out/result.txt"
    exit 1
fi
echo "PASS $target" | tee "$out/result.txt"
