#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# test-parallel.sh — полный прогон тестов на всех ядрах.
#
# Почему не просто `swift test`: две трети suites помечены @MainActor и
# в одном процессе идут по одной на главном потоке — это одно ядро.
# Здесь тесты собираются один раз, делятся на группы по suites, и каждая
# группа идёт отдельным процессом со своим главным потоком и своим TMPDIR
# (своя тестовая SQLite-база). Каждый процесс под test-watchdog.sh:
# если группа молчит STALL секунд без нагрузки на CPU, она снимается,
# а в итоге печатается, какой тест начался и не закончился.
#
# Использование:
#   ./scripts/test-parallel.sh                 # все ядра, все цели
#   SHARDS=8 ./scripts/test-parallel.sh        # 8 процессов
#   ./scripts/test-parallel.sh myCoderTests    # только одна цель
#   SKIP_BUILD=1 ./scripts/test-parallel.sh    # без пересборки
#   STALL=120 ./scripts/test-parallel.sh       # порог зависания, с
#
# Логи: logs/test-parallel/shard-N.log, итог: logs/test-parallel/summary.txt
# Код выхода: 0 — всё зелёное, 1 — есть упавшие или зависшие.
# Если SwiftPM не принимает --ignore-lock, каждый процесс работает со
# своей APFS-копией .build в /tmp/mycoder-par (удаляется следующим прогоном).
# ═══════════════════════════════════════════════════════════════
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

TARGET="${1:-}"
CPUS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
SHARDS="${SHARDS:-$CPUS}"
STALL="${STALL:-180}"
TIMEOUT="${TIMEOUT:-1800}"
OUT="$ROOT/logs/test-parallel"
TMPROOT="/tmp/mycoder-par"   # коротко: unix-сокеты в TMPDIR ограничены 104 символами

rm -rf "$OUT" "$TMPROOT"
mkdir -p "$OUT" "$TMPROOT"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    echo "━━━ Сборка тестов"
    swift build --build-tests 2>&1 | tee "$OUT/build.log" | grep -E "error:|warning:|Compiling|Build complete" | tail -5
    if [ "${PIPESTATUS[0]}" -ne 0 ]; then
        echo "Сборка упала, см. $OUT/build.log" >&2
        exit 1
    fi
fi

echo "━━━ Список тестов"
swift test list --skip-build >"$OUT/list.txt" 2>"$OUT/list.err" || {
    echo "swift test list упал, см. $OUT/list.err" >&2
    exit 1
}

# Два swift test в одной .build ждут лок друг друга. Если SwiftPM
# понимает --ignore-lock (в Swift 6 флаг есть, но скрыт из --help),
# процессы делят одну .build. Иначе каждый процесс получает свою
# копию .build: на APFS `cp -c` делает её мгновенно и без места на диске.
if swift test list --skip-build --ignore-lock >/dev/null 2>"$OUT/probe.err"; then
    MODE="ignore-lock"
else
    MODE="clone"
    if ! cp -c "$ROOT/Package.swift" "$TMPROOT/.clone-probe" 2>/dev/null; then
        echo "Внимание: cp -c не работает (не APFS?) — копии .build будут полными и займут место." >&2
    fi
fi
echo "━━━ Режим: $MODE"

# Группы suites → SHARDS фильтров, по числу тестов (большие первыми).
python3 - "$OUT/list.txt" "$SHARDS" "$TARGET" "$OUT" <<'PY'
import re, sys, collections
path, shards, target, out = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
groups = collections.Counter()
for line in open(path, errors="replace"):
    line = line.strip()
    if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*[/(]", line):
        continue
    if target and not line.startswith(target + "."):
        continue
    key = line.split("/", 1)[0] + ("/" if "/" in line else "")
    groups[key] += 1
bins = [[0, []] for _ in range(max(1, min(shards, len(groups))))]
for key, n in sorted(groups.items(), key=lambda kv: -kv[1]):
    b = min(bins, key=lambda x: x[0])
    b[0] += n
    b[1].append(key)
for i, (n, keys) in enumerate(bins, 1):
    with open(f"{out}/shard-{i}.filter", "w") as f:
        f.write("|".join(re.escape(k) for k in keys))
    with open(f"{out}/shard-{i}.count", "w") as f:
        f.write(str(n))
print(f"{sum(groups.values())} тестов в {len(groups)} группах → {len(bins)} процессов")
PY

echo "━━━ Прогон (логи: $OUT/shard-N.log; живой вывод: tail -f $OUT/shard-1.log)"
start=$(date +%s)
pids=""
for f in "$OUT"/shard-*.filter; do
    n="$(basename "$f" .filter | sed 's/shard-//')"
    mkdir -p "$TMPROOT/$n"
    (
        export TMPDIR="$TMPROOT/$n/"
        if [ "$MODE" = "ignore-lock" ]; then
            set -- --ignore-lock
        else
            cp -cR "$ROOT/.build" "$TMPROOT/$n/build" 2>/dev/null \
                || cp -R "$ROOT/.build" "$TMPROOT/$n/build"
            set -- --scratch-path "$TMPROOT/$n/build"
        fi
        WATCHDOG_LOG="$OUT/shard-$n.log" WATCHDOG_STALL="$STALL" WATCHDOG_TIMEOUT="$TIMEOUT" \
            "$SCRIPT_DIR/test-watchdog.sh" swift test --skip-build "$@" \
            --disable-sandbox --filter "$(cat "$f")" >"$OUT/shard-$n.watchdog" 2>&1
        echo $? >"$OUT/shard-$n.exit"
    ) &
    pids="$pids $!"
done

for p in $pids; do
    wait "$p"
done
echo "━━━ Готово за $(( $(date +%s) - start )) с"

python3 - "$OUT" <<'PY'
import glob, os, re, sys
out = sys.argv[1]
st_start = re.compile(r'^◇ Test (.+?) started\.')
st_end = re.compile(r'^[✔✘➜] Test (.+?) (?:passed|failed|skipped)')
st_fail = re.compile(r'^✘ Test (.+?) (?:failed|recorded an issue)')
st_time = re.compile(r'^[✔✘] Test (.+?) (?:passed|failed) after ([0-9.]+) seconds')
xc_start = re.compile(r"^Test Case '(.+?)' started\.")
xc_end = re.compile(r"^Test Case '(.+?)' (passed|failed|skipped) \(([0-9.]+) seconds\)")
lines_out, bad, slow = [], False, []
for log in sorted(glob.glob(f"{out}/shard-*.log"), key=lambda p: int(re.findall(r"(\d+)", os.path.basename(p))[0])):
    n = re.findall(r"(\d+)", os.path.basename(log))[0]
    code = open(f"{out}/shard-{n}.exit").read().strip() if os.path.exists(f"{out}/shard-{n}.exit") else "?"
    started, ended, failed = [], set(), set()
    for raw in open(log, errors="replace"):
        line = raw.rstrip("\n")
        if m := st_start.match(line): started.append(m.group(1))
        elif m := xc_start.match(line): started.append(m.group(1))
        if m := st_end.match(line): ended.add(m.group(1))
        if m := st_fail.match(line): failed.add(m.group(1))
        if m := st_time.match(line): slow.append((float(m.group(2)), m.group(1)))
        if m := xc_end.match(line):
            ended.add(m.group(1)); slow.append((float(m.group(3)), m.group(1)))
            if m.group(2) == "failed": failed.add(m.group(1))
    stuck = [t for t in dict.fromkeys(started) if t not in ended]
    status = {"0": "ок", "124": "ЗАВИС (снят watchdog)"}.get(code, f"код {code}")
    if code != "0" or failed: bad = True
    lines_out.append(f"процесс {n}: {status}; начато {len(set(started))}, упало {len(failed)}")
    for t in sorted(failed): lines_out.append(f"    упал: {t}")
    if code == "124":
        for t in stuck[-10:]: lines_out.append(f"    не закончился: {t}")
lines_out.append("")
lines_out.append("Самые медленные тесты:")
for secs, name in sorted(slow, reverse=True)[:15]:
    lines_out.append(f"    {secs:8.2f} с  {name}")
text = "\n".join(lines_out)
print(text)
open(f"{out}/summary.txt", "w").write(text + "\n")
sys.exit(1 if bad else 0)
PY
