#!/usr/bin/env bash
# Watchdog для длинных swift test/build прогонов.
#
# Зачем: 2026-12-05 убитая оболочка оставила осиротевший swift-test,
# который часами держал лок .build, а новый прогон молча ждал лок.
# Этот скрипт:
#   1. Перед запуском убивает осиротевших (PPID=1) swift-test/PackageTests.
#   2. Запускает команду, пишет вывод в лог.
#   3. Убивает ВСЁ дерево процессов команды при: общем таймауте
#      (WATCHDOG_TIMEOUT, по умолчанию 1200 c) или отсутствии роста лога
#      (WATCHDOG_STALL, по умолчанию 240 c).
#   4. Пробрасывает exit-код команды (124 — срабатывание watchdog'а).
#
# Использование:
#   ./scripts/test-watchdog.sh swift test --jobs 14 --disable-sandbox --filter X
#   WATCHDOG_TIMEOUT=600 WATCHDOG_STALL=120 ./scripts/test-watchdog.sh swift build
set -uo pipefail

TIMEOUT="${WATCHDOG_TIMEOUT:-1200}"
STALL="${WATCHDOG_STALL:-240}"
LOG="${WATCHDOG_LOG:-logs/watchdog-run.log}"
mkdir -p "$(dirname "$LOG")"

descendants() {
    local p
    for p in $(pgrep -P "$1" 2>/dev/null); do
        echo "$p"
        descendants "$p"
    done
}

kill_tree() {
    local root="$1"
    local targets
    targets="$(descendants "$root") $root"
    # shellcheck disable=SC2086
    kill -TERM $targets 2>/dev/null || true
    sleep 2
    # shellcheck disable=SC2086
    kill -KILL $targets 2>/dev/null || true
}

# An isolated series has its own build and process group. Do not inspect
# or signal unrelated orphan processes in that mode. Its own child tree
# is still monitored and terminated on timeout below.
sweep_orphans="${WATCHDOG_SWEEP_ORPHANS:-1}"
if [ "$sweep_orphans" != "0" ]; then
    for pid in $(pgrep -f "swift-test|myCoderPackageTests" 2>/dev/null); do
        ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
        if [ "$ppid" = "1" ]; then
            echo "watchdog: killing orphan pid=$pid"
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
    sleep 1
else
    echo "watchdog: orphan sweep disabled (isolated process group)"
fi

echo "watchdog: start pid=$$ timeout=${TIMEOUT}s stall=${STALL}s log=$LOG cmd: $*"
"$@" >"$LOG" 2>&1 &
run_pid=$!

start=$(date +%s)
last_change=$start
last_size=-1
while kill -0 "$run_pid" 2>/dev/null; do
    sleep 5
    # The command may have finished during the poll. A late wake must not
    # replace its real exit status with a watchdog failure.
    kill -0 "$run_pid" 2>/dev/null || break
    now=$(date +%s)
    size=$(stat -f %z "$LOG" 2>/dev/null || echo 0)
    if [ "$size" != "$last_size" ]; then
        last_size=$size
        last_change=$now
    else
        # Фаза линковки/долгих тестов может молчать в лог, но жечь CPU —
        # это прогресс, а не зависание. Суммируем %CPU дерева запуска.
        cpu_total=0
        for p in $run_pid $(descendants "$run_pid"); do
            c=$(ps -o %cpu= -p "$p" 2>/dev/null | tr -d ' ')
            [ -n "$c" ] && cpu_total=$(awk -v a="$cpu_total" -v b="$c" 'BEGIN{print a+b}')
        done
        cpu_int=$(printf "%.0f" "$cpu_total" 2>/dev/null || echo 0)
        if [ "$cpu_int" -ge 10 ]; then
            last_change=$now
        fi
    fi
    if [ $((now - start)) -ge "$TIMEOUT" ]; then
        echo "watchdog: TIMEOUT ${TIMEOUT}s reached — killing tree of $run_pid" >&2
        kill_tree "$run_pid"
        wait "$run_pid" 2>/dev/null
        exit 124
    fi
    if [ $((now - last_change)) -ge "$STALL" ]; then
        echo "watchdog: STALL no output growth for ${STALL}s — killing tree of $run_pid" >&2
        kill_tree "$run_pid"
        wait "$run_pid" 2>/dev/null
        exit 124
    fi
done

wait "$run_pid"
code=$?
if [ "$sweep_orphans" = "0" ] && [ "$code" = "0" ]; then
    # Bind the successful child's output before returning control to the
    # shard driver; the series archiver rechecks the exact file and hash.
    python3 - "$LOG" <<'PY_LOG' || exit 1
from hashlib import sha256
import sys

digest = sha256()
with open(sys.argv[1], "rb") as stream:
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(block)
print(f"watchdog: child-log-sha256 {digest.hexdigest()}")
PY_LOG
fi
echo "watchdog: command exited code=$code elapsed=$(( $(date +%s) - start ))s"
exit "$code"
