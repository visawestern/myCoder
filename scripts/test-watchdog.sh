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
sweep_orphans="${WATCHDOG_SWEEP_ORPHANS:-1}"
series_xunit="${WATCHDOG_SERIES_SWIFT_XUNIT:-0}"
if [ "$series_xunit" = "1" ]; then
    # Refuse a foreign or stale report before creating logs or launching tests.
    if [ "$sweep_orphans" != "0" ] ||
        [[ ! "$LOG" =~ ^/.*/logs/test-parallel-series/[0-9a-f]{32}/attempt-(0[1-9]|10)/report/chunk-[0-9]{4}\.log$ ]]; then
        echo "watchdog: Swift xUnit requires an owned series report path" >&2
        exit 1
    fi
    owner="${LOG%/*}"
    for level in report attempt series archive; do
        if [ ! -d "$owner" ] || [ -L "$owner" ]; then
            echo "watchdog: invalid owned series directory ($level)" >&2
            exit 1
        fi
        owner="${owner%/*}"
    done
    xml="${LOG%.log}.xml"
    if [ -e "$LOG" ] || [ -L "$LOG" ] || [ -e "$xml" ] || [ -L "$xml" ]; then
        echo "watchdog: owned series output already exists" >&2
        exit 1
    fi
else
    mkdir -p "$(dirname "$LOG")"
fi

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
    # Bind the successful child's own raw receipts before returning control
    # to the shard driver. Swift xUnit is a sibling, never an external path.
    python3 - "$LOG" "$series_xunit" <<'PY_LOG' || exit 1
from hashlib import sha256
import os
from pathlib import Path
import re
import stat
import sys

log = Path(sys.argv[1])
evidence = [("child-log", log)]
if sys.argv[2] == "1":
    parents = log.parents
    if (len(parents) < 4 or parents[0].name != "report"
            or not re.fullmatch(r"attempt-(0[1-9]|10)", parents[1].name)
            or not re.fullmatch(r"[0-9a-f]{32}", parents[2].name)
            or parents[3].name != "test-parallel-series"
            or any(parents[index].is_symlink() for index in range(4))
            or not re.fullmatch(r"chunk-[0-9]{4}\.log", log.name)):
        sys.exit("watchdog: Swift xUnit path is not owned by an isolated series attempt")
    evidence.append(("child-xunit", log.with_suffix(".xml")))

proof = []
for name, path in evidence:
    digest = sha256()
    try:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or (name == "child-xunit" and info.st_size == 0):
                sys.exit(f"watchdog: invalid receipt {path.name}")
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
    except OSError as error:
        sys.exit(f"watchdog: no usable receipt {path.name}: {error.strerror}")
    proof.append(f"watchdog: {name}-sha256 {digest.hexdigest()}")
print("\n".join(proof))
PY_LOG
fi
echo "watchdog: command exited code=$code elapsed=$(( $(date +%s) - start ))s"
exit "$code"
