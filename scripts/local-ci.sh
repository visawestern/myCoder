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
changed=$(git diff --name-only "$base" "$target" -- '*.swift')
printf '%s -> %s\n' "$base" "$target"
if [[ -n "$changed" ]]; then
    echo "Swift changed. Required diff coverage >= 95%."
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
}
verify_tree
[[ $(uname -s) == Darwin ]] || { echo 'Native macOS runner required.' >&2; exit 1; }
unset MYCODER_SCOPED_TEST_TARGET MYCODER_INCREMENTAL_RELEASE SKIP_TESTS SKIP_BUILD
export PYTHONDONTWRITEBYTECODE=1
root="$HOME/Library/Logs/myCoder/local-ci/$target"
mkdir -p "$root"
out=$(mktemp -d "$root/run.XXXXXXXX")
echo "Local reports: $out"
printf '%s -> %s\n' "$base" "$target" > "$out/diff-coverage.txt"
failed=0
stage() {
    local name=$1
    shift
    echo "Running $name"
    if "$@" >"$out/$name.log" 2>&1; then
        echo "$name PASS" >> "$out/stages.txt"
    else
        echo "$name FAIL" | tee -a "$out/stages.txt" >&2
        tail -n 12 "$out/$name.log" >&2
        failed=1
    fi
}
stage artifacts python3 scripts/check_repo_artifacts.py "$target"
for script in verify_vendor_sqlite test_verify_offline_swiftpm test_ci_commits test_try_question_changes \
              test_diff_coverage test_build_app_preflight test_parallel_scratch_isolation test_parallel_summary \
              test_native_acceptance_report test_repo_artifacts test_project_facts; do
    stage "$script" python3 "scripts/$script.py"
done
stage facts python3 scripts/gen_project_facts.py --check
stage offline ./scripts/verify-offline-swiftpm.sh
stage toolchain swift --version
stage build swift build --disable-sandbox --build-tests
if grep -Eq 'warning:|error:' "$out/build.log"; then
    echo 'Build emitted diagnostics' >&2
    failed=1
fi
stage lint swift run --disable-sandbox mycoder-lint
stage ratchet python3 scripts/lint_ratchet.py --check
if grep -qx 'build PASS' "$out/stages.txt"; then
    stage native python3 scripts/local_native_gate.py "$out"
    stage parallel env SKIP_BUILD=1 ./scripts/test-parallel.sh
    if [[ -f logs/test-parallel/summary.txt ]]; then
        cp logs/test-parallel/summary.txt "$out/parallel-summary.txt"
    fi
fi
verify_tree
if [[ -n "$changed" ]]; then
    if python3 scripts/try_question_changes.py "$base" >"$out/try-question.json"; then
        stage changed-lint swift run --disable-sandbox mycoder-lint --check-try-question-diff "$out/try-question.json"
    else
        failed=1
    fi
    if ! THRESHOLD=95 ./scripts/diff-coverage.sh "$base" >>"$out/diff-coverage.txt" 2>&1; then
        echo 'Diff coverage failed' >&2
        failed=1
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
