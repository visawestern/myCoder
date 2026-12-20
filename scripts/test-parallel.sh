#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# test-parallel.sh — полный прогон тестов на всех ядрах.
#
# Почему не просто `swift test`: две трети suites помечены @MainActor и
# в одном процессе идут по одной на главном потоке — это одно ядро.
# Здесь тесты собираются один раз, suites делятся на небольшие порции,
# и SHARDS процессов разбирают их из очереди, каждый со своим главным
# потоком и своим TMPDIR
# (своя тестовая SQLite-база). Каждый процесс под test-watchdog.sh:
# если группа молчит STALL секунд без нагрузки на CPU, она снимается,
# а в итоге печатается, какой тест начался и не закончился.
#
# Использование:
#   ./scripts/test-parallel.sh                 # все ядра, все цели
#   SHARDS=8 ./scripts/test-parallel.sh        # 8 процессов
#   ./scripts/test-parallel.sh MyCoderCoreTests  # только одна цель
#     (цели: MyCoderCoreTests, MyCoderStorageTests, MyCoderServicesTests,
#      MyCoderLintTests, myCoderTests, myCoderManualTests)
#   SKIP_BUILD=1 ./scripts/test-parallel.sh    # без пересборки
#   STALL=120 ./scripts/test-parallel.sh       # порог зависания, с
#
# Логи: logs/test-parallel/chunk-NNNN.log, итог: logs/test-parallel/summary.txt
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
# Дефолт — половина ядер: 16 процессов на 16 ядрах + живое приложение
# давят память/CPU, порции умирали посреди тестов (14.12, chunks 0013/0046).
DEFAULT_SHARDS=$(( CPUS / 2 ))
[ "$DEFAULT_SHARDS" -lt 2 ] && DEFAULT_SHARDS=2
SHARDS="${SHARDS:-$DEFAULT_SHARDS}"
STALL="${STALL:-180}"
TIMEOUT="${TIMEOUT:-1800}"
OUT="$ROOT/logs/test-parallel"
TMPROOT="/tmp/mycoder-par"   # коротко: unix-сокеты в TMPDIR ограничены 104 символами

rm -rf "$OUT" "$TMPROOT"
mkdir -p "$OUT" "$TMPROOT"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    echo "━━━ Сборка тестов"
    swift build --build-tests 2>&1 | tee "$OUT/build.log" \
        | grep -E '^\[[0-9]+/[0-9]+\] Compiling |^Build complete|^([^:]+:[0-9]+:[0-9]+: )?warning: ' | tail -5
    build_status=("${PIPESTATUS[@]}")
    if [ "${build_status[1]}" -ne 0 ]; then
        echo "Не удалось сохранить журнал сборки: $OUT/build.log" >&2
        exit 1
    fi
    if [ "${build_status[0]}" -ne 0 ]; then
        # Progress may follow the first error. Show only bounded source
        # diagnostics from this checkout, without dumping the full log.
        diagnostics=$(BUILD_LOG_ROOT="$ROOT/" awk '
            BEGIN { root = ENVIRON["BUILD_LOG_ROOT"] }
            {
                line = $0
                if (index(line, root) == 1) line = substr(line, length(root) + 1)
                else if (line !~ /^(myCoder\/|Package\.swift:)/) next
                if (line !~ /\.swift:[0-9]+:[0-9]+: (fatal )?error: / || seen[line]++) next
                print "  " substr(line, 1, 320)
                if (++shown == 8) exit
            }
        ' "$OUT/build.log")
        if [ -n "$diagnostics" ]; then
            printf 'Ошибки компиляции (до 8 строк):\n%s\n' "$diagnostics" >&2
        fi
        echo "Сборка упала, см. $OUT/build.log" >&2
        exit 1
    fi
fi

echo "━━━ Список тестов"
swift test list --skip-build >"$OUT/list.txt" 2>"$OUT/list.err" || {
    echo "swift test list упал, см. $OUT/list.err" >&2
    exit 1
}

# Два swift test в одной .build ждут лок друг друга. Проба флага
# --ignore-lock проходит для `swift test list`, но сам `swift test`
# при старте 16 процессов всё равно уходит в «build.db is locked»
# (прогон 14.12: половина порций не стартовала). Поэтому дефолт —
# clone: каждый процесс получает свою копию .build (на APFS `cp -c`
# делает её мгновенно и почти без места). Ignore-lock — только
# осознанно через PAR_IGNORE_LOCK=1 на машинах, где он реально снят.
if [ "${PAR_IGNORE_LOCK:-0}" = "1" ] \
   && swift test list --skip-build --ignore-lock >/dev/null 2>"$OUT/probe.err"; then
    MODE="ignore-lock"
else
    MODE="clone"
    if ! cp -c "$ROOT/Package.swift" "$TMPROOT/.clone-probe" 2>/dev/null; then
        echo "Внимание: cp -c не работает (не APFS?) — копии .build будут полными и займут место." >&2
    fi
fi
echo "━━━ Режим: $MODE"

# Suites → небольшие порции (примерно по 1/6 доли одного процесса) в
# очереди, крупные первыми. Процессы берут следующую порцию, как только
# освобождаются, — один долгий suite не держит остальные ядра пустыми.
python3 - "$OUT/list.txt" "$SHARDS" "$TARGET" "$OUT" <<'PY'
import re, sys, collections, os
path, shards, target, out = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
# Группа → (библиотека, число тестов). У Swift Testing id кончается
# скобками `name()`/`name(arg:)`, у XCTest — `Class/testMethod` без скобок.
groups = collections.Counter()
lib = {}
for line in open(path, errors="replace"):
    line = line.strip()
    if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*[/(]", line):
        continue
    if target and not line.startswith(target + "."):
        continue
    key = line.split("/", 1)[0] + ("/" if "/" in line else "")
    groups[key] += 1
    lib[key] = "swift-testing" if line.endswith(")") else "xctest"
total = sum(groups.values())
size = max(1, total // max(1, shards * 6))
# Порция содержит тесты одной библиотеки: процесс запускает только её
# (--disable-xctest / --disable-swift-testing). Иначе SwiftPM в каждой
# порции перечисляет XCTest-классы и гоняет XCTest с пустым выбором.
chunks = []
for kind in ("swift-testing", "xctest"):
    cur, n = [], 0
    for key, cnt in sorted(((k, c) for k, c in groups.items() if lib[k] == kind), key=lambda kv: -kv[1]):
        cur.append(key); n += cnt
        if n >= size:
            chunks.append((n, kind, cur)); cur, n = [], 0
    if cur:
        chunks.append((n, kind, cur))
chunks.sort(key=lambda c: -c[0])
os.makedirs(f"{out}/queue", exist_ok=True)
for i, (cnt, kind, keys) in enumerate(chunks, 1):
    with open(f"{out}/queue/{i:04d}", "w") as f:
        f.write(kind + "\n" + "|".join(re.escape(k) for k in keys) + "\n")
    with open(f"{out}/chunk-{i:04d}.count", "w") as f:
        f.write(str(cnt))
xc = sum(c for c, k, _ in chunks if k == "xctest")
print(f"{total} тестов ({xc} XCTest) в {len(groups)} группах → {len(chunks)} порций на {shards} процессов")
PY

mkdir -p "$OUT/claimed"
echo "━━━ Прогон (логи порций: $OUT/chunk-NNNN.log)"
start=$(date +%s)

# Прогон одной порции под watchdog; код выхода — в chunk-N.exit.
run_chunk() {
    WATCHDOG_LOG="$OUT/chunk-$1.log" WATCHDOG_STALL="$STALL" WATCHDOG_TIMEOUT="$TIMEOUT" \
        "$SCRIPT_DIR/test-watchdog.sh" swift test --skip-build "$extra" "$only" \
        --disable-sandbox --filter "$(sed -n 2p "$OUT/claimed/$1")" >"$OUT/chunk-$1.watchdog" 2>&1
    echo $? >"$OUT/chunk-$1.exit"
}

worker() {
    local w="$1" c t0 kind
    local extra only
    # Расходимся по старту: одновременные cp -cR .build — шторм метаданных.
    sleep "$w"
    mkdir -p "$TMPROOT/$w"
    export TMPDIR="$TMPROOT/$w/"
    if [ "$MODE" = "ignore-lock" ]; then
        extra="--ignore-lock"
    else
        cp -cR "$ROOT/.build" "$TMPROOT/$w/build" 2>/dev/null \
            || cp -R "$ROOT/.build" "$TMPROOT/$w/build"
        extra="--scratch-path=$TMPROOT/$w/build"
    fi
    for c in $(ls "$OUT/queue"); do
        # mv атомарен: порцию получает ровно один процесс.
        mv "$OUT/queue/$c" "$OUT/claimed/$c" 2>/dev/null || continue
        t0=$(date +%s)
        kind="$(sed -n 1p "$OUT/claimed/$c")"
        if [ "$kind" = "xctest" ]; then only="--disable-swift-testing"; else only="--disable-xctest"; fi
        run_chunk "$c"
        # Упал, не начав ни одного теста, — сбой запуска, а не тестов:
        # один повтор. Первый вывод остаётся в chunk-N.first.log, и
        # итог печатает его причину, даже если повтор прошёл.
        if [ "$(cat "$OUT/chunk-$c.exit")" != "0" ] && ! grep -q "started\." "$OUT/chunk-$c.log"; then
            mv "$OUT/chunk-$c.log" "$OUT/chunk-$c.first.log"
            run_chunk "$c"
        fi
        echo "$w $t0 $(date +%s)" >"$OUT/chunk-$c.time"
        echo "  порция $c: код $(cat "$OUT/chunk-$c.exit"), $(( $(date +%s) - t0 )) с, процесс $w"
    done
}

pids=""
w=1
while [ "$w" -le "$SHARDS" ]; do
    worker "$w" &
    pids="$pids $!"
    w=$((w + 1))
done
for p in $pids; do
    wait "$p"
done
wall=$(( $(date +%s) - start ))
echo "━━━ Готово за $wall с"

python3 - "$OUT" "$SHARDS" "$wall" <<'PY'
import glob, os, re, sys
from collections import Counter
out, shards, wall = sys.argv[1], int(sys.argv[2]), max(1, int(sys.argv[3]))
st_start = re.compile(r'^◇ Test (.+?) started\.')
st_end = re.compile(r'^[✔✘➜↷] Test (.+) (?:passed|failed)(?: after [0-9.]+ seconds\b.*|\.?)$')
st_skip = re.compile(r'^[✔✘➜↷] Test ("(?:\\.|[^"\\])*"|.+?) skipped(?:[.:].*)?$')
st_fail = re.compile(r'^✘ Test (.+?) (?:failed|recorded an issue)')
st_time = re.compile(r'^[✔✘] Test (.+?) (?:passed|failed) after ([0-9.]+) seconds')
xc_start = re.compile(r"^Test Case '(.+?)' started\.")
xc_end = re.compile(r"^Test Case '(.+?)' (passed|failed|skipped) \(([0-9.]+) seconds\)")
def read(p, default=""):
    return open(p).read().strip() if os.path.exists(p) else default
st_issue = re.compile(r'^✘ Test (.+?) recorded an issue at (.+)$')
st_run = re.compile(r'^run with \d+ tests?')   # итог прогона, не тест
err_line = re.compile(r'error|fatal|crash|signal|could not|cannot|unable', re.I)
res, bad, slow, chunk_times, busy = [], False, [], [], {}
for log in sorted(glob.glob(f"{out}/chunk-[0-9][0-9][0-9][0-9].log")):
    c = re.findall(r"chunk-(\d+)\.log", log)[0]
    code = read(f"{out}/chunk-{c}.exit", "?")
    tm = read(f"{out}/chunk-{c}.time").split()
    secs = int(tm[2]) - int(tm[1]) if len(tm) == 3 else 0
    if tm: busy[tm[0]] = busy.get(tm[0], 0) + secs
    expected = read(f"{out}/chunk-{c}.count", "?")
    chunk_times.append((secs, c, expected))
    started, ended, failed, issues = [], Counter(), set(), {}
    skipped = 0
    text_lines = [raw.rstrip("\n") for raw in open(log, errors="replace")]
    for line in text_lines:
        if m := st_start.match(line):
            if m.group(1) != "run":  # Swift Testing's run banner is not a test.
                started.append(m.group(1))
        elif m := xc_start.match(line):
            started.append(m.group(1))
        if m := st_end.match(line):
            if not st_run.match(m.group(1)):
                ended[m.group(1)] += 1
        elif m := st_skip.match(line):
            ended[m.group(1)] += 1
            skipped += 1
        if m := st_fail.match(line): failed.add(m.group(1))
        if m := st_issue.match(line): issues.setdefault(m.group(1), m.group(2))
        if m := st_time.match(line): slow.append((float(m.group(2)), m.group(1)))
        if m := xc_end.match(line):
            ended[m.group(1)] += 1
            slow.append((float(m.group(3)), m.group(1)))
            if m.group(2) == "failed": failed.add(m.group(1))
            if m.group(2) == "skipped": skipped += 1
    failed = {t for t in failed if not st_run.match(t)}
    # Display names can repeat in different suites. Require one terminal
    # event per start rather than treating one completion as proof for all.
    unfinished = list((Counter(started) - ended).elements())
    observed_tests = bool(started or skipped)
    if code != "0" or failed or unfinished or not observed_tests:
        bad = True
        status = "ЗАВИСЛА (снята watchdog)" if code == "124" else f"код {code}"
        if code == "0" and not observed_tests:
            status = "ни один тест не запущен"
        elif code == "0" and unfinished:
            status = "не все начатые тесты завершились"
        res.append(f"порция {c}: {status}, {secs} с, начато {len(started)} из {expected}, упало {len(failed)}")
        for t in sorted(failed):
            res.append(f"    упал: {t}")
            if t in issues: res.append(f"        {issues[t][:300]}")
        for t in unfinished[-10:]:
            res.append(f"    не закончился: {t}")
        if not observed_tests:
            # Процесс упал до первого теста: причина — в его собственном выводе.
            tail = [l for l in text_lines if err_line.search(l)][-6:] or text_lines[-6:]
            res += [f"    вывод: {l[:300]}" for l in tail]
    first = f"{out}/chunk-{c}.first.log"
    if os.path.exists(first):
        # Первый запуск не дошёл до тестов; повтор — сама порция выше.
        lines_first = [raw.rstrip("\n") for raw in open(first, errors="replace")]
        tail = [l for l in lines_first if err_line.search(l)][-6:] or lines_first[-6:]
        res.append(f"порция {c}: первый запуск упал до тестов, повтор {'прошёл' if code == '0' and not failed else 'тоже упал'}")
        res += [f"    вывод: {l[:300]}" for l in tail]
slow = [(t, n) for t, n in slow if not st_run.match(n)]
left = len(os.listdir(f"{out}/queue")) if os.path.isdir(f"{out}/queue") else 0
planned = {os.path.basename(p).split("-")[1].split(".")[0] for p in glob.glob(f"{out}/chunk-*.count")}
missing = sorted(planned - {c for _, c, _ in chunk_times})
if not planned or left or missing:
    bad = True
    res.append(f"Неполный прогон: запланировано {len(planned)}, не взято {left}, без лога {missing}")
lines = [f"Порций: {len(chunk_times)}, не взято: {left}, общее время {wall} с",
         f"Загрузка процессов: {100 * sum(busy.values()) // (shards * wall)}% "
         f"(занятость каждого: " + ", ".join(f"{w}:{busy[w]}с" for w in sorted(busy, key=int)) + ")"]
lines += res or ["Упавших и зависших нет."]
lines.append("")
lines.append("Самые долгие порции (с, номер, тестов):")
for secs, c, cnt in sorted(chunk_times, reverse=True)[:8]:
    lines.append(f"    {secs:5d} с  порция {c}  ({cnt} тестов)")
lines.append("Самые медленные тесты (у @MainActor-тестов время включает очередь к главному потоку процесса):")
for secs, name in sorted(slow, reverse=True)[:15]:
    lines.append(f"    {secs:8.2f} с  {name}")
text = "\n".join(lines)
print(text)
open(f"{out}/summary.txt", "w").write(text + "\n")
sys.exit(1 if bad else 0)
PY
