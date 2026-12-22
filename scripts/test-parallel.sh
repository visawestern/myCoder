#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# test-parallel.sh — полный прогон тестов на всех ядрах.
#
# Почему не просто `swift test`: две трети suites помечены @MainActor и
# в одном процессе идут по одной на главном потоке — это одно ядро.
# Здесь тесты собираются один раз, suites делятся на небольшие порции,
# и SHARDS процессов разбирают их из очереди. Каждая порция имеет свой
# главный поток и временный каталог (свою тестовую SQLite-базу).
# Каждый процесс под test-watchdog.sh:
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
# своей APFS-копией .build в отдельном /tmp-каталоге этого прогона.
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
BUILD_PATH="$ROOT/.build"
build_flags=()
series_attempt="${MYCODER_NATIVE_SERIES_ATTEMPT:-}"
if [ -n "$series_attempt" ]; then
    # The series driver pre-creates an isolated, ignored attempt directory.
    # Do not reuse either the canonical reports or the canonical .build.
    if [[ ! "$series_attempt" =~ ^[0-9a-f]{32}/attempt-(0[1-9]|10)$ ]] ||
        [ "$#" -ne 0 ] || [ "${SKIP_BUILD:-0}" = "1" ] || [ "${PAR_IGNORE_LOCK:-0}" = "1" ]; then
        echo "Некорректная настройка полного последовательного прогона." >&2
        exit 1
    fi
    series_base="$ROOT/logs/test-parallel-series"
    series_root="$series_base/${series_attempt%%/*}"
    attempt_dir="$series_base/$series_attempt"
    for dir in "$ROOT/logs" "$series_base" "$series_root" "$attempt_dir"; do
        if [ ! -d "$dir" ] || [ -L "$dir" ]; then
            echo "Каталог отчётов прогона отсутствует или является ссылкой: $dir" >&2
            exit 1
        fi
    done
    OUT="$attempt_dir/report"
    BUILD_PATH="$series_root/build"
    if [ -L "$BUILD_PATH" ] || [ -L "$ROOT/logs/.test-parallel.lock.log" ]; then
        echo "Каталог сборки или файл блокировки серии является ссылкой." >&2
        exit 1
    fi
    build_flags=(--scratch-path "$BUILD_PATH")
fi
mkdir -p "$ROOT/logs" || exit 1
# Keep the lock file beside the reports, not in the directory we replace.
# Python already runs the planner; its flock works with the open descriptor
# borrowed from Bash 3.2 on macOS, without requiring the Linux flock utility.
# The driver and workers keep the lock until they stop writing reports.
# Close it at Swift/watchdog boundaries: a detached test helper must not
# keep this checkout locked after the driver and workers have exited.
exec 9>>"$ROOT/logs/.test-parallel.lock.log" || exit 1
python3 - 9>&9 <<'PY_LOCK' || exit 1
import errno
import fcntl
import sys

try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError as error:
    if error.errno in (errno.EACCES, errno.EAGAIN, errno.EWOULDBLOCK):
        sys.exit("В этой рабочей копии уже выполняется параллельный прогон тестов.")
    sys.exit(f"Не удалось заблокировать журналы параллельного прогона: {error}")
PY_LOCK
if [ -n "$series_attempt" ]; then
    # Exclusive creation prevents overwriting evidence even with a replayed ID.
    mkdir "$OUT" || exit 1
else
    rm -rf "$OUT"
    mkdir -p "$OUT" || exit 1
fi

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    echo "━━━ Сборка тестов"
    swift build --build-tests ${build_flags[@]+"${build_flags[@]}"} 9>&- 2>&1 | tee "$OUT/build.log" \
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
swift test list --skip-build ${build_flags[@]+"${build_flags[@]}"} 9>&- >"$OUT/list.txt" 2>"$OUT/list.err" || {
    echo "swift test list упал, см. $OUT/list.err" >&2
    exit 1
}

# Separate checkouts may run concurrently. Use a short path for Unix sockets,
# and never clean an older run's directory before starting this one.
TMPROOT=$(mktemp -d /tmp/mycoder-par.XXXXXXXX) || {
    echo "Не удалось создать временный каталог для порций." >&2
    exit 1
}
scratch_cleanup_safe=1
cleanup_shard_scratch() {
    if [ "$scratch_cleanup_safe" -eq 1 ]; then rm -rf -- "$TMPROOT"; fi
}
trap cleanup_shard_scratch EXIT

# Два swift test в одной .build ждут лок друг друга. Проба флага
# --ignore-lock проходит для `swift test list`, но сам `swift test`
# при старте 16 процессов всё равно уходит в «build.db is locked»
# (прогон 14.12: половина порций не стартовала). Поэтому дефолт —
# clone: каждый процесс получает свою копию .build (на APFS `cp -c`
# делает её мгновенно и почти без места). Ignore-lock — только
# осознанно через PAR_IGNORE_LOCK=1 на машинах, где он реально снят.
if [ "${PAR_IGNORE_LOCK:-0}" = "1" ] \
   && swift test list --skip-build --ignore-lock 9>&- >/dev/null 2>"$OUT/probe.err"; then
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
python3 - "$OUT/list.txt" "$SHARDS" "$TARGET" "$OUT" <<'PY' || exit 1
import re, sys, collections, os
path, shards, target, out = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
# Группа — (библиотека, suite). Один класс может содержать тесты обеих
# библиотек: Swift Testing id оканчивается скобкой, XCTest — именем метода.
groups = collections.Counter()
ids = collections.defaultdict(list)
# Swift identifiers can be Cyrillic, emoji, or other Unicode. Validate the
# discovery record structure, not an ASCII approximation of identifier syntax.
# Unknown nonempty records must stop the run instead of shrinking its census.
component = r"[^.\s/()]+"
qualified = rf"{component}\.{component}"
# Swift 6.3.3 can append a source location to a Swift Testing ID in
# discovery, while xUnit reports the same ID without the location.
swift_id = re.compile(
    rf"(?P<id>{qualified}(?:/{component})*\([^()\s/]*\))"
    r"(?:/[^\r\n]+\.swift:[1-9][0-9]*:[1-9][0-9]*)?"
)
xc_id = re.compile(rf"{qualified}(?:/{component})+")
seen = set()
with open(path, encoding="utf-8") as listing:
    for number, raw in enumerate(listing, start=1):
        line = raw.strip()
        if not line:
            continue
        if match := swift_id.fullmatch(line):
            line = match.group("id")
            kind = "swift-testing"
        elif xc_id.fullmatch(line):
            kind = "xctest"
        else:
            sys.exit(f"Некорректная запись обнаружения тестов (строка {number}): {line[:160]}")
        if line in seen:
            sys.exit(f"Неоднозначный идентификатор теста (строка {number}): {line[:160]}")
        seen.add(line)
        if target and not line.startswith(target + "."):
            continue
        key = (kind, line.split("/", 1)[0] + ("/" if "/" in line else ""))
        groups[key] += 1
        ids[key].append(line)
total = sum(groups.values())
size = max(1, total // max(1, shards * 6))
# Порция содержит тесты одной библиотеки: процесс запускает только её
# (--disable-xctest / --disable-swift-testing). Иначе SwiftPM в каждой
# порции перечисляет XCTest-классы и гоняет XCTest с пустым выбором.
# This mounted AppKit suite asserts zero unexpected feed evaluations.
# A dedicated process prevents unrelated suites from sharing its UI event loop.
isolated = ("swift-testing", "myCoderTests.ChatFeedBodyIsolationTests/")
chunks = []
for kind in ("swift-testing", "xctest"):
    cur, n = [], 0
    for key, cnt in sorted(((k, c) for k, c in groups.items() if k[0] == kind and k != isolated),
                           key=lambda kv: -kv[1]):
        cur.append(key); n += cnt
        if n >= size:
            chunks.append((n, kind, cur)); cur, n = [], 0
    if cur:
        chunks.append((n, kind, cur))
chunks.sort(key=lambda c: -c[0])
if isolated in groups:
    chunks.append((groups[isolated], isolated[0], [isolated]))
os.makedirs(f"{out}/queue", exist_ok=True)
for i, (cnt, kind, keys) in enumerate(chunks, 1):
    with open(f"{out}/queue/{i:04d}", "w", encoding="utf-8") as f:
        # SwiftPM searches for a regex match; a module name can be the
        # suffix of another module. Global IDs may still carry a location
        # in Swift Testing's filter input, so allow its separator.
        filters = ["^" + re.escape(key) + ("" if key.endswith("/") else r"(?:/|$)")
                   for _, key in keys]
        f.write(kind + "\n" + "|".join(filters) + "\n")
    with open(f"{out}/chunk-{i:04d}.count", "w") as f:
        f.write(str(cnt))
    with open(f"{out}/chunk-{i:04d}.ids", "w", encoding="utf-8") as f:
        f.writelines(test_id + "\n" for key in keys for test_id in ids[key])
    if keys == [isolated]:
        with open(f"{out}/chunk-{i:04d}.isolated", "w", encoding="utf-8") as f:
            f.write("native UI\n")
xc = sum(c for c, k, _ in chunks if k == "xctest")
print(f"{total} тестов ({xc} XCTest) в {len(groups)} группах → {len(chunks)} порций на {shards} процессов")
PY

# После отбора цели порций может быть меньше, чем запрошено процессов.
# Не ждём старта и не клонируем .build для процессов без работы.
chunk_count=0
for count_file in "$OUT"/chunk-*.count; do
    if [ -f "$count_file" ] && [ ! -f "${count_file%.count}.isolated" ]; then
        chunk_count=$((chunk_count + 1))
    fi
done
workers="$SHARDS"
if [ "$workers" -gt "$chunk_count" ]; then workers="$chunk_count"; fi
if [ "$workers" -lt "$SHARDS" ]; then
    echo "━━━ Запуск $workers обычных процессов вместо $SHARDS: порций $chunk_count"
    SHARDS="$workers"
    [ "$SHARDS" -gt 0 ] || SHARDS=1
fi

mkdir -p "$OUT/claimed"
echo "━━━ Прогон (логи порций: $OUT/chunk-NNNN.log)"
swift_testing_width=""
# The public ARM macOS runner has three logical CPUs and 7 GB. Swift Testing
# enqueues all cases by default. Swift 6.3.3 admits at most this many cases
# before starting each case's time limit; --num-workers is XCTest-only.
# Gate the experimental Swift Testing setting to the verified toolchain.
if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ "${RUNNER_OS:-}" = "macOS" ] &&
   [ "${RUNNER_ARCH:-}" = "ARM64" ] && [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ]; then
    case "$(swift --version 9>&- 2>/dev/null)" in
        "Apple Swift version 6.3.3 ("*)
            swift_testing_width=2
            echo "━━━ macOS CI: Swift Testing 6.3.3, не более $swift_testing_width активных тест-кейсов на процесс"
            ;;
        *)
            echo "━━━ macOS CI: предел Swift Testing не проверен для этой версии; действуют настройки инструментария"
            ;;
    esac
fi
start=$(date +%s)

# Прогон одной порции под watchdog; код выхода — в chunk-N.exit.
run_chunk() {
    local chunk="$1" chunk_tmp="$2"
    shift 2
    if ! mkdir -p -- "$chunk_tmp"; then
        printf 'Не удалось создать временный каталог порции.\n' >"$OUT/chunk-$chunk.log"
        echo 1 >"$OUT/chunk-$chunk.exit"
        return
    fi
    # Fresh test processes on the same build worker must not share SQLite
    # fixtures. Match ProjectDatabaseManager's explicit temp override too.
    local -a scoped_env
    scoped_env=("TMPDIR=$chunk_tmp/" "MYCODER_TEST_TMP=$chunk_tmp"
        "WATCHDOG_LOG=$OUT/chunk-$chunk.log" "WATCHDOG_STALL=$STALL" "WATCHDOG_TIMEOUT=$TIMEOUT")
    if [ -n "${series_attempt:-}" ]; then
        local bind_xunit=0
        if [ "$only" = "--disable-xctest" ]; then bind_xunit=1; fi
        scoped_env+=("WATCHDOG_SWEEP_ORPHANS=0" "WATCHDOG_SERIES_SWIFT_XUNIT=$bind_xunit")
    fi
    if [ "$only" = "--disable-xctest" ] && [ -n "${swift_testing_width:-}" ]; then
        scoped_env+=("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$swift_testing_width")
    fi
    env "${scoped_env[@]}" \
        "$SCRIPT_DIR/test-watchdog.sh" swift test --skip-build "$extra" "$only" \
        --disable-sandbox --filter "$(sed -n 2p "$OUT/claimed/$chunk")" "$@" 9>&- >"$OUT/chunk-$chunk.watchdog" 2>&1
    echo $? >"$OUT/chunk-$chunk.exit"
}

run_attempt() {
    local chunk="$1" kind="$2" xml="$OUT/chunk-$1.xml" chunk_tmp="$3"
    shift 3
    if [ "$kind" = "swift-testing" ]; then
        # Ordinary reruns clear an old report. The private series watchdog
        # instead refuses and preserves any pre-existing artifact.
        if [ -z "${series_attempt:-}" ] && ! rm -f -- "$xml"; then
            echo "Не удалось очистить отчёт Swift Testing." >"$OUT/chunk-$chunk.log"
            echo 1 >"$OUT/chunk-$chunk.exit"
            return
        fi
        run_chunk "$chunk" "$chunk_tmp" "$@" --xunit-output "$xml"
    else
        run_chunk "$chunk" "$chunk_tmp"
    fi
}

chunk_matches_phase() {
    if [ -f "$OUT/chunk-$2.isolated" ]; then
        [ "$1" = "isolated" ]
    else
        [ "$1" = "parallel" ]
    fi
}

worker() {
    local w="$1" phase="${2:-parallel}" c t0 kind
    local extra only has_work=0
    local -a test_flags=()
    if [ "$phase" = "isolated" ]; then test_flags+=(--no-parallel); fi
    # Первый процесс запускается сразу, остальные по-прежнему разнесены
    # на секунду: одновременные cp -cR .build — шторм метаданных.
    if [ "$phase" = "parallel" ] && [ "$w" -gt 1 ]; then sleep "$((w - 1))"; fi
    for c in "$OUT"/queue/[0-9]*; do
        if [ -f "$c" ] && chunk_matches_phase "$phase" "${c##*/}"; then
            has_work=1
            break
        fi
    done
    [ "$has_work" -eq 1 ] || return 0
    local setup_log="$OUT/worker-$w.setup.log" build="$TMPROOT/$w/build"
    if ! mkdir -p "$TMPROOT/$w" >"$setup_log" 2>&1; then return 1; fi
    export TMPDIR="$TMPROOT/$w/"
    if [ "$MODE" = "ignore-lock" ]; then
        extra="--ignore-lock"
    else
        if ! cp -cR "$BUILD_PATH" "$build" >>"$setup_log" 2>&1; then
            # A failed clone can leave a partial directory. Copying onto it
            # nests .build instead of creating a usable shard scratch path.
            if ! rm -rf -- "$build" >>"$setup_log" 2>&1 \
                || ! cp -R "$BUILD_PATH" "$build" >>"$setup_log" 2>&1; then
                return 1
            fi
        fi
        extra="--scratch-path=$build"
    fi
    for c in $(ls "$OUT/queue"); do
        chunk_matches_phase "$phase" "$c" || continue
        # mv атомарен: порцию получает ровно один процесс.
        mv "$OUT/queue/$c" "$OUT/claimed/$c" 2>/dev/null || continue
        t0=$(date +%s)
        kind="$(sed -n 1p "$OUT/claimed/$c")"
        if [ "$kind" = "xctest" ]; then only="--disable-swift-testing"; else only="--disable-xctest"; fi
        # Console output may be incomplete after a crash or forced stop.
        # A missing start line is not proof that no tests ran. Keep the
        # original exit code, test log and watchdog log for either framework.
        run_attempt "$c" "$kind" "$TMPROOT/$w/$c" ${test_flags[@]+"${test_flags[@]}"}
        echo "$w $t0 $(date +%s)" >"$OUT/chunk-$c.time"
        echo "  порция $c: код $(cat "$OUT/chunk-$c.exit"), $(( $(date +%s) - t0 )) с, процесс $w"
    done
}

# If the parent is interrupted with workers still alive, leave their private
# scratch directory alone. Only a completed join makes cleanup safe.
scratch_cleanup_safe=0
export MYCODER_DEFAULTS_MANIFEST="$TMPROOT"
pids=""
w=1
while [ "$w" -le "$workers" ]; do
    worker "$w" &
    pids="$pids $!"
    w=$((w + 1))
done
worker_errors=""
w=0
for p in $pids; do
    w=$((w + 1))
    wait "$p" || worker_errors="$worker_errors $w:$?"
done
# The native probe needs its own process with no other shard still running.
isolated_worker=$((workers + 1))
( worker "$isolated_worker" isolated ) || worker_errors="$worker_errors $isolated_worker:$?"
scratch_cleanup_safe=1
defaults_cleanup_failed=0
if compgen -G "$TMPROOT/com.mycoder.tests.*" >/dev/null; then
    # Keep the original shard results even when cleanup rejects a domain.
    if ! python3 "$SCRIPT_DIR/finish_test_defaults.py" "$TMPROOT" 2>&1 | tee "$OUT/defaults-cleanup.log"; then
        defaults_cleanup_failed=1
    fi
fi
wall=$(( $(date +%s) - start ))
echo "━━━ Готово за $wall с"

MYCODER_SHARD_DEFAULTS_CLEANUP_FAILED="$defaults_cleanup_failed" \
MYCODER_SHARD_WORKER_ERRORS="$worker_errors" python3 - "$OUT" "$SHARDS" "$wall" <<'PY'
import glob, math, os, re, sys
from collections import Counter
from xml.etree import ElementTree
out, shards, wall = sys.argv[1], int(sys.argv[2]), max(1, int(sys.argv[3]))
native_feed = "myCoderTests.ChatFeedBodyIsolationTests/"
st_start = re.compile(r'^◇ Test (.+?) started\.')
st_end = re.compile(r'^[✔✘➜↷] Test (.+) (?:passed|failed)(?: after [0-9.]+ seconds\b.*|\.?)$')
st_skip = re.compile(r'^[✔✘➜↷] Test ("(?:\\.|[^"\\])*"|.+?) skipped(?:[.:].*)?$')
st_fail = re.compile(r'^✘ Test (.+?) (?:failed|recorded an issue)')
st_time = re.compile(r'^[✔✘] Test (.+?) (?:passed|failed) after ([0-9.]+) seconds')
xc_start = re.compile(r"^Test Case '(.+?)' started(?:\.| at .+)$")
xc_end = re.compile(r"^Test Case '(.+?)' (passed|failed|skipped) \(([0-9.]+) seconds\)")
def read(p, default=""):
    return open(p, encoding="utf-8").read().strip() if os.path.exists(p) else default

def swift_report(stem, expected_count):
    # JUnitXMLRecorder emits one row per test function, not per argument.
    # A row without an end time and without an explicit skip never completed.
    planned = read(stem + ".ids").splitlines()
    if not planned or str(len(planned)) != expected_count or len(set(planned)) != len(planned):
        return 0, 0, "отсутствует или повреждён план идентификаторов Swift Testing"
    isolated = any(test.startswith(native_feed) for test in planned)
    try:
        root = ElementTree.parse(stem + ".xml").getroot()
    except (OSError, ElementTree.ParseError):
        return 0, 0, "нет полного отчёта xUnit Swift Testing"
    if root.tag != "testsuites" or len(root) != 1:
        return 0, 0, "неожиданная структура отчёта xUnit Swift Testing"
    suite = root[0]
    if suite.tag != "testsuite" or suite.get("name") != "TestResults":
        return 0, 0, "неожиданный набор в отчёте xUnit Swift Testing"

    results, completed, skipped, failed_cases = Counter(), 0, 0, 0
    for case in suite:
        owner, name = case.get("classname"), case.get("name")
        if case.tag != "testcase" or not owner or not name:
            return completed, failed_cases, "нет полного идентификатора теста в отчёте xUnit"
        # Swift Testing XML flattens the module and every containing type
        # into classname. Discovery prints Module.function() for a global
        # test or Module.Suite/Nested/function() for a suite member.
        types = owner.split(".")
        if not all(types) or "/" in owner or "/" in name:
            return completed, failed_cases, "некорректный идентификатор теста в отчёте xUnit"
        if len(types) == 1:
            test_id = owner + "." + name
        else:
            test_id = ".".join(types[:2]) + "/" + "/".join([*types[2:], name])
        results[test_id] += 1
        outcomes = [child.tag for child in case]
        if any(len(child) for child in case):
            return completed, failed_cases, "вложенный результат в отчёте xUnit: " + test_id[:180]
        if outcomes == ["skipped"]:
            skipped += 1
        elif any(tag not in {"failure", "error"} for tag in outcomes):
            return completed, failed_cases, "неожиданный результат xUnit: " + test_id[:180]
        else:
            failed_cases += bool(outcomes)
            try:
                duration = float(case.attrib["time"])
            except (KeyError, ValueError):
                return completed, failed_cases, "тест не завершён в отчёте xUnit: " + test_id[:180]
            if not math.isfinite(duration) or duration < 0:
                return completed, failed_cases, "некорректное время завершения xUnit: " + test_id[:180]
        completed += 1

    plan = Counter(planned)
    if results != plan:
        missing = list((plan - results).elements())[:3]
        extra = list((results - plan).elements())[:3]
        return completed, failed_cases, f"идентификаторы xUnit не совпадают с планом: нет {missing}, лишние {extra}"
    if isolated and skipped:
        return completed, failed_cases, "нативная проверка ленты пропущена"
    if (failed_cases or suite.get("tests") != str(completed - skipped) or suite.get("skipped") != str(skipped)
            or suite.get("failures") != "0" or suite.get("errors") != "0"):
        return completed, failed_cases, "счётчики xUnit Swift Testing не подтверждают полный успешный прогон"
    return completed, failed_cases, ""

def xctest_report(stem, expected_count, events):
    # Darwin names the module and nested class. Corelibs XCTest normally
    # omits the module, so only an unambiguous plan alias can count on Linux.
    planned = read(stem + ".ids").splitlines()
    if not planned or str(len(planned)) != expected_count or len(set(planned)) != len(planned):
        return "отсутствует или повреждён план идентификаторов XCTest"
    full, aliases = {}, {}
    for test_id in planned:
        owner, sep, method = test_id.rpartition("/")
        if not sep or not owner or not method:
            return "некорректный идентификатор XCTest в плане"
        owner = owner.replace("/", ".")
        if "." not in owner or not all(owner.split(".")):
            return "некорректный идентификатор XCTest в плане"
        full_key = (owner, method)
        if full_key in full:
            return "неоднозначные полные идентификаторы XCTest в плане"
        full[full_key] = test_id
        alias = (owner.rsplit(".", 1)[-1], method)
        if alias in aliases:
            aliases[alias] = None
        else:
            aliases[alias] = test_id

    def identity(event):
        if event.startswith("-[") and event.endswith("]"):
            owner, sep, method = event[2:-1].rpartition(" ")
        else:
            owner, sep, method = event.rpartition(".")
        if not sep or not owner or not method:
            return None
        return (full if "." in owner else aliases).get((owner, method))

    plan = Counter(planned)
    started, completed = Counter(), Counter()
    for is_start, event in events:
        test_id = identity(event)
        if test_id is None:
            return f"XCTest: неизвестный или неоднозначный идентификатор {event[:180]}"
        if is_start:
            started[test_id] += 1
        else:
            # Each case must have started once before its own terminal.
            # Different cases can interleave in any order.
            if started[test_id] != 1 or completed[test_id]:
                return "завершение XCTest без одного предшествующего старта: " + test_id[:180]
            completed[test_id] += 1
    for phase, resolved in (("старты", started), ("завершения", completed)):
        if resolved != plan:
            missing = list((plan - resolved).elements())[:3]
            extra = list((resolved - plan).elements())[:3]
            return f"{phase} XCTest не совпадают с планом: нет {missing}, лишние {extra}"
    return ""

st_issue = re.compile(r'^✘ Test (.+?) recorded an issue at (.+)$')
st_run = re.compile(r'^run with \d+ tests?')   # итог прогона, не тест
err_line = re.compile(r'error|fatal|crash|signal|could not|cannot|unable', re.I)
swift_helper_signal = re.compile(
    r"error: Process '[^'\r\n]*\bswiftpm-testing-helper(?:[ \t][^'\r\n]*)?'"
    r" exited with unexpected signal code ([1-9][0-9]{0,2})\s*$"
)
watchdog_stop = re.compile(
    r"watchdog: (?:(?:STALL no output growth for ([1-9][0-9]{0,8})s)"
    r"|(?:TIMEOUT ([1-9][0-9]{0,8})s reached)) — killing tree of [1-9][0-9]*"
)


def watchdog_tail(stem):
    try:
        with open(stem + ".watchdog", "rb") as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - 4096))
            return stream.read(4096).decode("utf-8", errors="replace").splitlines()[-4:]
    except OSError:
        return []


res, bad, slow, chunk_times, busy = [], False, [], [], {}
if os.environ.get("MYCODER_SHARD_DEFAULTS_CLEANUP_FAILED") == "1":
    bad = True
    res.append("Сбой очистки зарегистрированных тестовых настроек: см. defaults-cleanup.log")
for failure in os.environ.get("MYCODER_SHARD_WORKER_ERRORS", "").split():
    worker, _, code = failure.partition(":")
    bad = True
    res.append(f"Процесс {worker} остановился до завершения: код {code}")
    try:
        with open(f"{out}/worker-{worker}.setup.log", encoding="utf-8", errors="replace") as diagnostics:
            setup = diagnostics.read().splitlines()[-4:]
    except OSError:
        setup = []
    res.extend(f"    подготовка: {line[:300]}" for line in setup)
for log in sorted(glob.glob(f"{out}/chunk-[0-9][0-9][0-9][0-9].log")):
    if not os.path.isfile(log):
        continue
    try:
        with open(log, encoding="utf-8", errors="replace") as stream:
            text_lines = [line.rstrip("\n") for line in stream]
    except OSError:
        continue
    c = re.findall(r"chunk-(\d+)\.log", log)[0]
    code = read(f"{out}/chunk-{c}.exit", "?")
    tm = read(f"{out}/chunk-{c}.time").split()
    secs = int(tm[2]) - int(tm[1]) if len(tm) == 3 else 0
    if tm: busy[tm[0]] = busy.get(tm[0], 0) + secs
    stem = f"{out}/chunk-{c}"
    expected = read(stem + ".count", "?")
    claim = read(f"{out}/claimed/{c}").splitlines()
    kind = claim[0] if claim else ""
    chunk_times.append((secs, c, expected))
    started, ended, failed, issues = [], Counter(), set(), {}
    xctest_events = []
    skipped = 0
    for line in text_lines:
        if m := st_start.match(line):
            if m.group(1) != "run":  # Swift Testing's run banner is not a test.
                started.append(m.group(1))
        elif m := xc_start.match(line):
            started.append(m.group(1))
            xctest_events.append((True, m.group(1)))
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
            xctest_events.append((False, m.group(1)))
            slow.append((float(m.group(3)), m.group(1)))
            if m.group(2) == "failed": failed.add(m.group(1))
            if m.group(2) == "skipped": skipped += 1
    failed = {t for t in failed if not st_run.match(t)}
    # Display names can repeat in different suites. Require one terminal
    # event per start rather than treating one completion as proof for all.
    unfinished = list((Counter(started) - ended).elements())
    observed_tests = bool(started or skipped)
    report_problem = ""
    progress = f"начато {len(started)} из {expected}"
    failures = len(failed)
    if kind == "swift-testing":
        completed, failures, report_problem = swift_report(stem, expected)
        failed = {name for name in failed if not name.startswith("case passing ")}
        progress = f"завершено {completed} из {expected}"
        # Human-readable output remains diagnostic. Parallel writes and
        # parameter case events are not authoritative completion evidence.
        incomplete = bool(report_problem)
    elif kind == "xctest":
        report_problem = xctest_report(stem, expected, xctest_events)
        incomplete = bool(report_problem or failed or unfinished or not observed_tests)
    else:
        report_problem = "нет сведений о тестовом режиме порции"
        incomplete = True
    if code != "0" or incomplete:
        bad = True
        status = "ЗАВИСЛА (снята watchdog)" if code == "124" else f"код {code}"
        if code == "0" and report_problem:
            status = "не подтверждён полный прогон"
        elif code == "0" and not observed_tests:
            status = "ни один тест не запущен"
        elif code == "0" and unfinished:
            status = "не все начатые тесты завершились"
        res.append(f"порция {c}: {status}, {secs} с, {progress}, упало {failures}")
        if report_problem:
            res.append(f"    отчёт: {report_problem[:300]}")
        # A process can die after printing test starts but before finishing
        # xUnit. Report the exit reason, not its potentially sensitive command.
        if kind == "swift-testing" and code not in {"0", "124"}:
            signals = {int(match[1]) for line in text_lines
                       if (match := swift_helper_signal.search(line)) and int(match[1]) <= 127}
            if signals:
                values = ", ".join(map(str, sorted(signals)[:3]))
                res.append(f"    SwiftPM: тестовый процесс завершился по сигналу {values}")
        if code == "124":
            for line in reversed(watchdog_tail(stem)):
                if match := watchdog_stop.fullmatch(line):
                    reason = (f"нет роста журнала {match[1]} с" if match[1]
                              else f"истёк общий лимит {match[2]} с")
                    res.append(f"    watchdog: {reason}")
                    break
        for t in sorted(failed):
            res.append(f"    упал: {t}")
            if t in issues: res.append(f"        {issues[t][:300]}")
        if kind == "xctest":
            for t in unfinished[-10:]:
                res.append(f"    не закончился: {t}")
        elif kind == "swift-testing" and code == "124":
            for t in unfinished[-10:]:
                res.append(f"    без финальной строки в текстовом логе: {t}")
        if not observed_tests:
            # Процесс упал до первого теста: причина — в его собственном выводе.
            tail = [l for l in text_lines if err_line.search(l)][-6:] or text_lines[-6:]
            res += [f"    вывод: {l[:300]}" for l in tail]
    first = f"{out}/chunk-{c}.first.log"
    if os.path.exists(first):
        # Older workers replaced the first status on retry. Its original
        # outcome is not available; a subsequent green log cannot prove it.
        bad = True
        lines_first = [raw.rstrip("\n") for raw in open(first, errors="replace")]
        tail = [l for l in lines_first if err_line.search(l)][-6:] or lines_first[-6:]
        res.append(f"порция {c}: исход первой попытки не подтверждён; повтор не засчитывается")
        res += [f"    вывод: {l[:300]}" for l in tail]
slow = [(t, n) for t, n in slow if not st_run.match(n)]
left = len(os.listdir(f"{out}/queue")) if os.path.isdir(f"{out}/queue") else 0
planned = {os.path.basename(p).split("-")[1].split(".")[0] for p in glob.glob(f"{out}/chunk-*.count")}
required_markers = set()
for c in sorted(planned):
    stem = f"{out}/chunk-{c}"
    ids = read(stem + ".ids").splitlines()
    native_ids = [identity for identity in ids if identity.startswith(native_feed)]
    if native_ids:
        required_markers.add(stem + ".isolated")
        claim = read(f"{out}/claimed/{c}").splitlines()
        if native_ids != ids or claim[:1] != ["swift-testing"]:
            bad = True
            res.append(f"порция {c}: нативная проверка ленты не запланирована отдельно")
actual_markers = set(glob.glob(f"{out}/chunk-*.isolated"))
if len(required_markers) > 1 or actual_markers != required_markers or any(
        os.path.islink(path) or not os.path.isfile(path) or read(path) != "native UI"
        for path in required_markers):
    bad = True
    res.append("нативная проверка ленты не запланирована отдельно: отсутствует или лишняя метка порции")
missing = sorted(planned - {c for _, c, _ in chunk_times})
for c in missing:
    if not os.path.isfile(f"{out}/claimed/{c}"):
        continue
    # The watchdog can exit before Swift's log exists. Preserve its own
    # evidence rather than making a claimed launch indistinguishable from
    # a lost queue item. Even exit 0 cannot prove complete test execution.
    try:
        with open(f"{out}/chunk-{c}.exit", "rb") as stream:
            raw_code = stream.read(5)
    except OSError:
        raw_code = b""
    status = "нет кода завершения"
    if re.fullmatch(rb"[0-9]{1,3}\n?", raw_code) and int(raw_code) <= 255:
        status = f"код {int(raw_code)}"
    res.append(f"порция {c}: отсутствует журнал тестов, {status}")
    tail = watchdog_tail(f"{out}/chunk-{c}")
    res.extend(f"    watchdog: {line[:300]}" for line in tail if line.strip())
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
