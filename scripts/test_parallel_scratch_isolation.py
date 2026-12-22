#!/usr/bin/env python3
"""Run the real parallel driver against concurrent fake Swift invocations."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


DRIVER = Path(__file__).with_name("test-parallel.sh")
SWIFT = """#!/bin/sh
if [ "$*" != 'test list --skip-build' ]; then
    printf 'unexpected swift command: %s\\n' "$*" >&2
    exit 2
fi
printf 'FixtureTests.Demo/testOne\\n'
"""
WATCHDOG = """#!/usr/bin/env python3
import os
from pathlib import Path
import sys
import time

own = os.environ["TEST_OWNER"]
sync = Path(os.environ["FIXTURE_SYNC"])
scratch = Path(os.environ["TMPDIR"])
fixture_db = scratch / f"test-db-{own}"
fixture_db.write_text(f"fixture-{own}", encoding="utf-8")
(sync / f"ready-{own}").write_text(str(scratch), encoding="utf-8")
other = "b" if own == "a" else "a-checked"
deadline = time.monotonic() + 10
while not (sync / f"ready-{other}").exists() and time.monotonic() < deadline:
    time.sleep(0.02)

try:
    assert (sync / f"ready-{other}").exists(), "fixture synchronization failed"
    assert fixture_db.read_text(encoding="utf-8") == f"fixture-{own}"
    build = next(Path(arg.split("=", 1)[1]) for arg in sys.argv if arg.startswith("--scratch-path="))
    assert (build / "fixture").read_text(encoding="utf-8") == f"fixture-{own}"
except (AssertionError, OSError) as error:
    Path(os.environ["WATCHDOG_LOG"]).write_text(f"error: {error}\\n", encoding="utf-8")
    raise SystemExit(71)
finally:
    if own == "a":
        (sync / "ready-a-checked").touch()

Path(os.environ["WATCHDOG_LOG"]).write_text(
    "Test Case 'Demo.testOne' started.\\nTest Case 'Demo.testOne' passed (0.001 seconds).\\n",
    encoding="utf-8")
"""


SAME_CHECKOUT_WATCHDOG = """#!/usr/bin/env python3
import os
from pathlib import Path
import time

sync = Path(os.environ["FIXTURE_SYNC"])
log = Path(os.environ["WATCHDOG_LOG"])
if os.environ["TEST_OWNER"] == "first":
    live_log = log.parent / "live-first.log"
    live_log.write_text("first run still reporting", encoding="utf-8")
    (sync / "first-ready").touch()
    deadline = time.monotonic() + 10
    while not (sync / "release-first").exists() and time.monotonic() < deadline:
        time.sleep(0.02)
    if not live_log.is_file():
        log.write_text("error: first run's live journal was deleted\\n", encoding="utf-8")
        raise SystemExit(71)

log.write_text(
    "Test Case 'Demo.testOne' started.\\nTest Case 'Demo.testOne' passed (0.001 seconds).\\n",
    encoding="utf-8")
"""


SHARD_WATCHDOG = """#!/usr/bin/env python3
import os
from pathlib import Path
import sqlite3
import sys

chunk_log = Path(os.environ["WATCHDOG_LOG"])
selection = sys.argv[sys.argv.index("--filter") + 1]
suite = "First" if "First" in selection else "Second"
# Same precedence and relative path as ProjectDatabaseManager in a test run.
tmp = Path(os.environ["TMPDIR"])
test_tmp = Path(os.environ.get("MYCODER_TEST_TMP", os.environ["TMPDIR"]))
db = test_tmp / "mycoder-tests" / "default-home" / "fixture.sqlite"
db.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(db) as connection:
    connection.execute("CREATE TABLE IF NOT EXISTS fixture (owner TEXT NOT NULL)")
    before = connection.execute("SELECT owner FROM fixture").fetchall()
    connection.execute("INSERT INTO fixture VALUES (?)", (suite,))
(Path(os.environ["FIXTURE_SYNC"]) / suite).write_text(
    f"{tmp}\\n{test_tmp}\\n{before!r}\\n", encoding="utf-8")
chunk_log.write_text(
    f"Test Case '{suite}.testOne' started.\\n"
    f"Test Case '{suite}.testOne' passed (0.001 seconds).\\n", encoding="utf-8")
"""


class ParallelScratchIsolationTests(unittest.TestCase):
    def test_partial_clone_is_replaced_and_failed_worker_setup_is_reported(self):
        copying = r"""#!/usr/bin/env python3
import os
from pathlib import Path
import sys

option, source, destination = sys.argv[1:]
if option == "-c":
    # Keep the tiny APFS probe successful; the actual worker clone fails later.
    raise SystemExit(0)
if option == "-cR":
    partial = Path(destination)
    partial.mkdir()
    (partial / "partial-clone").touch()
    print("fixture: clone failed after creating its destination", file=sys.stderr)
    raise SystemExit(5)
if option != "-R":
    raise SystemExit(60)
mode = os.environ["FIXTURE_COPY_RESULT"]
if mode == "fail" or (mode == "fail-first" and Path(destination).parent.name == "1"):
    print("fixture: full copy failed", file=sys.stderr)
    raise SystemExit(6)
real_cp = os.environ["FIXTURE_SYSTEM_CP"]
os.execv(real_cp, [real_cp, option, source, destination])
"""
        watchdog = r"""#!/usr/bin/env python3
import os
from pathlib import Path
import sys

Path("fixture-watchdog-started").touch()
scratch = next(Path(arg.split("=", 1)[1]) for arg in sys.argv if arg.startswith("--scratch-path="))
log = Path(os.environ["WATCHDOG_LOG"])
if not (scratch / "fixture-build").is_file() or (scratch / "partial-clone").exists():
    log.write_text("error: passed an incomplete build to the shard\n", encoding="utf-8")
    raise SystemExit(72)
suite = "Peer" if "Peer" in sys.argv[sys.argv.index("--filter") + 1] else "Demo"
log.write_text(
    f"Test Case '{suite}.testOne' started.\nTest Case '{suite}.testOne' passed (0.001 seconds).\n",
    encoding="utf-8",
)
"""
        system_cp = shutil.which("cp")
        self.assertIsNotNone(system_cp)
        for result in ("success", "fail", "fail-first"):
            with self.subTest(result=result), tempfile.TemporaryDirectory(prefix="mc-clone-fallback-") as directory:
                root = Path(directory)
                scripts = root / "scripts"
                scripts.mkdir()
                (root / ".build").mkdir()
                (root / ".build" / "fixture-build").touch()
                (root / "Package.swift").touch()
                driver = scripts / DRIVER.name
                driver.write_text(DRIVER.read_text(encoding="utf-8").replace(
                    "/tmp/mycoder-par", str(root / "parallel")), encoding="utf-8")
                swift = SWIFT + ("printf 'FixtureTests.Peer/testOne\\n'\n" if result == "fail-first" else "")
                for path, script in ((root / "cp", copying), (root / "swift", swift),
                                     (scripts / "test-watchdog.sh", watchdog)):
                    path.write_text(script, encoding="utf-8")
                    path.chmod(0o755)
                environment = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}",
                               "SKIP_BUILD": "1", "SHARDS": "2" if result == "fail-first" else "1",
                               "PAR_IGNORE_LOCK": "0", "FIXTURE_COPY_RESULT": result,
                               "FIXTURE_SYSTEM_CP": system_cp}
                run = subprocess.run(
                    ["bash", str(driver)], cwd=root, env=environment, encoding="utf-8",
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
                )
                self.assertEqual(run.returncode, int(result != "success"), run.stdout)
                reports = root / "logs" / "test-parallel"
                summary = (reports / "summary.txt").read_text(encoding="utf-8")
                if result == "success":
                    self.assertTrue((root / "fixture-watchdog-started").exists())
                    self.assertIn("Упавших и зависших нет.", summary)
                else:
                    self.assertIn("Процесс 1 остановился до завершения: код 1", summary)
                    self.assertIn("fixture: full copy failed", summary)
                    if result == "fail":
                        self.assertFalse((root / "fixture-watchdog-started").exists(), run.stdout)
                        self.assertIn("не взято 1", summary)
                    else:
                        self.assertTrue((root / "fixture-watchdog-started").exists(), run.stdout)
                        self.assertIn("Порций: 2, не взято: 0", summary)
                        self.assertEqual(len(list(reports.glob("chunk-*.exit"))), 2)
                        self.assertTrue(all(path.read_text().strip() == "0"
                                            for path in reports.glob("chunk-*.exit")))
                self.assertFalse(list(root.glob("parallel.*")))

    def test_claimed_shard_without_test_log_reports_original_watchdog_status(self):
        with tempfile.TemporaryDirectory(prefix="mc-missing-test-log-") as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            (root / ".build").mkdir()
            (root / "Package.swift").touch()
            driver = scripts / DRIVER.name
            driver.write_text(DRIVER.read_text(encoding="utf-8").replace(
                "/tmp/mycoder-par", str(root / "parallel")), encoding="utf-8")
            swift = root / "swift"
            swift.write_text(SWIFT, encoding="utf-8")
            swift.chmod(0o755)
            watchdog = scripts / "test-watchdog.sh"
            watchdog.write_text(
                "#!/usr/bin/env python3\n"
                "import sys\n"
                "sys.stderr.write('early irrelevant line\\n' + 'padding\\n' * 800)\n"
                "sys.stderr.write('late line: ' + 'x' * 600 + '\\n')\n"
                "sys.stderr.write('fixture: could not open shard log\\n')\n"
                "raise SystemExit(86)\n",
                encoding="utf-8",
            )
            watchdog.chmod(0o755)
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "SKIP_BUILD": "1",
                   "SHARDS": "1", "PAR_IGNORE_LOCK": "0"}
            result = subprocess.run(
                ["bash", str(driver)], cwd=root, env=env, encoding="utf-8",
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
            )
            self.assertEqual(result.returncode, 1, result.stdout)
            out = root / "logs" / "test-parallel"
            self.assertTrue((out / "claimed/0001").is_file())
            self.assertEqual((out / "chunk-0001.exit").read_text().strip(), "86")
            self.assertFalse((out / "chunk-0001.log").exists())
            self.assertIn("fixture: could not open shard log", (out / "chunk-0001.watchdog").read_text())
            summary = (out / "summary.txt").read_text(encoding="utf-8")
            self.assertIn("порция 0001: отсутствует журнал тестов, код 86", summary)
            self.assertIn("fixture: could not open shard log", summary)
            self.assertNotIn("early irrelevant line", summary)
            self.assertNotIn("x" * 310, summary)
            self.assertNotIn("Упавших и зависших нет.", summary)
            self.assertFalse(list(root.glob("parallel.*")))

    def test_shard_outcome_is_preserved_when_registered_defaults_cleanup_fails(self):
        with tempfile.TemporaryDirectory(prefix="mc-shard-cleanup-") as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            (root / ".build").mkdir()
            (root / "Package.swift").touch()
            script = scripts / DRIVER.name
            script.write_text(DRIVER.read_text(encoding="utf-8").replace(
                "/tmp/mycoder-par", str(root / "parallel")), encoding="utf-8")
            swift = root / "swift"
            swift.write_text(SWIFT, encoding="utf-8")
            swift.chmod(0o755)
            watchdog = scripts / "test-watchdog.sh"
            watchdog.write_text(
                "#!/usr/bin/env python3\n"
                "import os\n"
                "from pathlib import Path\n"
                "code = int(os.environ['FIXTURE_SHARD_EXIT'])\n"
                "manifest = Path(os.environ['MYCODER_DEFAULTS_MANIFEST'])\n"
                "(manifest / 'com.mycoder.tests.fixture.00000000-0000-0000-0000-000000000001').touch()\n"
                "text = \"Test Case 'Demo.testOne' started.\\n\"\n"
                "if not code:\n"
                "    text += \"Test Case 'Demo.testOne' passed (0.001 seconds).\\n\"\n"
                "Path(os.environ['WATCHDOG_LOG']).write_text(text, encoding='utf-8')\n"
                "raise SystemExit(code)\n",
                encoding="utf-8",
            )
            watchdog.chmod(0o755)
            (scripts / "finish_test_defaults.py").write_text(
                "import os, sys\n"
                "from pathlib import Path\n"
                "assert len(list(Path(sys.argv[1]).glob('com.mycoder.tests.*'))) == 1\n"
                "print('fixture registered cleanup invoked', file=sys.stderr)\n"
                "raise SystemExit(int(os.environ['FIXTURE_CLEANUP_EXIT']))\n",
                encoding="utf-8",
            )

            reports = root / "logs" / "test-parallel"
            for shard_exit, cleanup_exit in ((0, 0), (0, 3), (124, 0), (124, 3)):
                with self.subTest(shard_exit=shard_exit, cleanup_exit=cleanup_exit):
                    env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "SKIP_BUILD": "1",
                           "SHARDS": "1", "PAR_IGNORE_LOCK": "0", "FIXTURE_SHARD_EXIT": str(shard_exit),
                           "FIXTURE_CLEANUP_EXIT": str(cleanup_exit)}
                    result = subprocess.run(
                        ["bash", str(script)], cwd=root, env=env, encoding="utf-8",
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
                    )
                    self.assertEqual(result.returncode, int(bool(shard_exit or cleanup_exit)), result.stdout)
                    self.assertTrue((reports / "summary.txt").is_file(), result.stdout)
                    summary = (reports / "summary.txt").read_text(encoding="utf-8")
                    self.assertIn("fixture registered cleanup invoked", result.stdout)
                    self.assertIn("fixture registered cleanup invoked",
                                  (reports / "defaults-cleanup.log").read_text(encoding="utf-8"))
                    self.assertEqual("ЗАВИСЛА (снята watchdog)" in summary, bool(shard_exit))
                    self.assertEqual("Сбой очистки зарегистрированных тестовых настроек" in summary,
                                     bool(cleanup_exit))
                    self.assertEqual("Упавших и зависших нет." in summary, not (shard_exit or cleanup_exit))
                    self.assertFalse(list(root.glob("parallel.*")))

    def test_watchdog_preserves_real_exit_after_a_delayed_poll(self):
        # Exercise the actual watchdog with a deterministic clock. The pgrep
        # stub prevents its startup sweep from seeing any unrelated process.
        wrapper = r"""
pgrep() { return 1; }
date() { if [ -e "$FIXTURE_ROOT/poll" ]; then echo 121; else echo 120; fi; }
sleep() {
    [ "$1" = 5 ] || return 0
    for ((i=0; i<300; i++)); do
        [ -s "$FIXTURE_ROOT/pid" ] && break
        command sleep 0.01
    done
    [ -s "$FIXTURE_ROOT/pid" ] || exit 70
    touch "$FIXTURE_ROOT/poll"
    if [ "$FIXTURE_CHILD_EXIT" = live ]; then return 0; fi
    touch "$FIXTURE_ROOT/finish"
    local pid
    read -r pid <"$FIXTURE_ROOT/pid"
    for ((i=0; i<300; i++)); do
        kill -0 "$pid" 2>/dev/null || return 0
        command sleep 0.01
    done
    exit 71
}
source "$@"
"""
        child = r"""
import os
from pathlib import Path
import time

root = Path(os.environ["FIXTURE_ROOT"])
(root / "pid").write_text(f"{os.getpid()}\n", encoding="utf-8")
deadline = time.monotonic() + 5
while not (root / "finish").exists() and time.monotonic() < deadline:
    time.sleep(0.005)
if not (root / "finish").exists():
    raise SystemExit(72)
raise SystemExit(int(os.environ["FIXTURE_CHILD_EXIT"]))
"""
        watchdog = DRIVER.with_name("test-watchdog.sh").resolve()
        for exit_code, expected in (("0", 0), ("7", 7), ("live", 124)):
            with self.subTest(exit_code=exit_code), tempfile.TemporaryDirectory(
                prefix="mycoder-watchdog-result-"
            ) as tmp:
                env = {**os.environ, "FIXTURE_ROOT": tmp, "FIXTURE_CHILD_EXIT": exit_code,
                       "WATCHDOG_TIMEOUT": "1", "WATCHDOG_STALL": "60",
                       "WATCHDOG_LOG": str(Path(tmp) / "watchdog.log")}
                result = subprocess.run(
                    ["bash", "-c", wrapper, "fixture", str(watchdog), "python3", "-c", child],
                    cwd=tmp, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    encoding="utf-8", timeout=10,
                )
                self.assertEqual(result.returncode, expected, result.stdout)
                self.assertEqual("TIMEOUT 1s reached" in result.stdout, exit_code == "live")

    def test_one_worker_does_not_reuse_database_temp_between_shards(self):
        for override in (False, True):
            with self.subTest(inherited_test_tmp=override), \
                    tempfile.TemporaryDirectory(prefix="mc-shard-db-") as directory:
                root = Path(directory)
                scripts = root / "scripts"
                scripts.mkdir()
                (root / ".build").mkdir()
                (root / "Package.swift").touch()
                script = scripts / DRIVER.name
                script.write_text(DRIVER.read_text(encoding="utf-8").replace(
                    "/tmp/mycoder-par", str(root / "parallel")), encoding="utf-8")
                watchdog = scripts / "test-watchdog.sh"
                watchdog.write_text(SHARD_WATCHDOG, encoding="utf-8")
                watchdog.chmod(0o755)
                swift = root / "swift"
                swift.write_text(SWIFT.replace(
                    "FixtureTests.Demo/testOne", "FixtureTests.First/testOne\\nFixtureTests.Second/testOne"),
                    encoding="utf-8")
                swift.chmod(0o755)
                upstream = root / "unrelated-fixture"
                upstream.mkdir()
                guard = upstream / "untouched"
                guard.touch()
                env = os.environ.copy()
                env.pop("PAR_IGNORE_LOCK", None)
                env.pop("MYCODER_TEST_TMP", None)
                if override:
                    env["MYCODER_TEST_TMP"] = str(upstream)
                env.update(PATH=f"{root}:{env['PATH']}", SKIP_BUILD="1", SHARDS="1",
                           FIXTURE_SYNC=str(root))
                result = subprocess.run(
                    ["bash", str(script)], cwd=root, env=env, encoding="utf-8",
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
                )
                self.assertEqual(result.returncode, 0, result.stdout)
                first, second = ((root / name).read_text(encoding="utf-8").splitlines()
                                 for name in ("First", "Second"))
                self.assertEqual(first[2], "[]")
                self.assertEqual(second[2], "[]", "second shard started with a previous shard's rows")
                self.assertEqual(first[0], first[1])
                self.assertEqual(second[0], second[1])
                self.assertNotEqual(first[0], second[0])
                self.assertFalse(Path(first[0]).exists())
                self.assertFalse(Path(second[0]).exists())
                self.assertEqual(list(upstream.iterdir()), [guard])

    def test_two_checkouts_do_not_delete_each_others_live_swift_scratch(self):
        with tempfile.TemporaryDirectory(prefix="mc-shard-") as directory:
            root = Path(directory)
            # Redirect the short production /tmp prefix (including the old
            # shared path) into this disposable fixture; don't touch real runs.
            scratch = root / "parallel"
            scratch.mkdir()
            guard = scratch / "unowned"
            guard.touch()
            driver = DRIVER.read_text(encoding="utf-8").replace("/tmp/mycoder-par", str(scratch))
            self.assertIn(str(scratch), driver)
            swift = root / "bin" / "swift"
            swift.parent.mkdir()
            swift.write_text(SWIFT, encoding="utf-8")
            swift.chmod(0o755)
            sync = root / "sync"
            sync.mkdir()

            def launch(owner):
                checkout = root / owner
                (checkout / "scripts").mkdir(parents=True)
                (checkout / ".build").mkdir()
                (checkout / ".build" / "fixture").write_text(f"fixture-{owner}", encoding="utf-8")
                (checkout / "Package.swift").touch()
                script = checkout / "scripts" / DRIVER.name
                script.write_text(driver, encoding="utf-8")
                watchdog = checkout / "scripts" / "test-watchdog.sh"
                watchdog.write_text(WATCHDOG, encoding="utf-8")
                watchdog.chmod(0o755)
                env = os.environ.copy()
                env.pop("PAR_IGNORE_LOCK", None)
                env.update(PATH=f"{swift.parent}:{env['PATH']}", SKIP_BUILD="1", SHARDS="1",
                           TEST_OWNER=owner, FIXTURE_SYNC=str(sync))
                return subprocess.Popen(
                    ["bash", str(script)], cwd=checkout, env=env, text=True,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                )

            active = []
            try:
                first = launch("a")
                active.append(first)
                end = time.monotonic() + 10
                while not (sync / "ready-a").is_file() and first.poll() is None and time.monotonic() < end:
                    time.sleep(0.02)
                self.assertTrue((sync / "ready-a").is_file(), "first worker did not acquire its scratch")
                second = launch("b")
                active.append(second)
                first_output, _ = first.communicate(timeout=15)
                second_output, _ = second.communicate(timeout=15)
                self.assertEqual(first.returncode, 0, first_output)
                self.assertEqual(second.returncode, 0, second_output)
                a_scratch = Path((sync / "ready-a").read_text(encoding="utf-8"))
                b_scratch = Path((sync / "ready-b").read_text(encoding="utf-8"))
                self.assertNotEqual(a_scratch, b_scratch)
                self.assertFalse(a_scratch.parent.parent.exists(), "completed run left its scratch root")
                self.assertFalse(b_scratch.parent.parent.exists(), "completed run left its scratch root")
                self.assertTrue(guard.exists(), "runner removed a pre-existing unowned directory")
            finally:
                for process in active:
                    if process.poll() is None:
                        process.kill()
                    process.communicate(timeout=15)


    def test_detached_child_does_not_own_runner_report_lock(self):
        stub = r"""#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
if Path(sys.argv[0]).name == "test-watchdog.sh":
    phase = "shard"
elif args == ["build", "--build-tests"]:
    phase = "build"
elif args == ["test", "list", "--skip-build", "--ignore-lock"]:
    phase = "probe"
elif args == ["test", "list", "--skip-build"]:
    phase = "list"
else:
    raise SystemExit(f"Unexpected Swift arguments: {args!r}")

if phase == os.environ.get("FIXTURE_HOLD_PHASE"):
    child = '''
from pathlib import Path
import time
Path("helper-ready").touch()
deadline = time.monotonic() + 20
while not Path("helper-release").is_file() and time.monotonic() < deadline:
    time.sleep(0.02)
Path("helper-finished").touch()
'''
    # Simulate a child that outlives the Swift command, without keeping
    # the driver's stdio pipes open. Its lifetime is independently bounded.
    subprocess.Popen([sys.executable, "-c", child], close_fds=False, start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

if phase == "shard":
    Path(os.environ["WATCHDOG_LOG"]).write_text(
        "Test Case 'Demo.testOne' started.\nTest Case 'Demo.testOne' passed (0.001 seconds).\n",
        encoding="utf-8",
    )
elif phase == "build":
    print("Build complete! (0.001s)")
else:
    print("FixtureTests.Demo/testOne")
"""
        for phase in ("build", "list", "probe", "shard"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory(prefix="mc-shard-lock-child-") as directory:
                root = Path(directory)
                scripts = root / "scripts"
                scripts.mkdir()
                (root / ".build").mkdir()
                (root / "Package.swift").touch()
                driver = scripts / DRIVER.name
                driver.write_text(DRIVER.read_text(encoding="utf-8").replace(
                    "/tmp/mycoder-par", str(root / "parallel")), encoding="utf-8")
                for entry in (root / "swift", scripts / "test-watchdog.sh"):
                    entry.write_text(stub, encoding="utf-8")
                    entry.chmod(0o755)
                def run(hold_phase):
                    return subprocess.run(
                        ["bash", str(driver)], cwd=root, encoding="utf-8",
                        env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "SKIP_BUILD": "0",
                             "SHARDS": "1", "PAR_IGNORE_LOCK": "1", "GITHUB_ACTIONS": "false",
                             "FIXTURE_HOLD_PHASE": hold_phase},
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
                    )
                ready, finished = root / "helper-ready", root / "helper-finished"
                try:
                    first = run(phase)
                    self.assertEqual(first.returncode, 0, first.stdout)
                    deadline = time.monotonic() + 5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertTrue(ready.exists(), "detached fixture child did not start")
                    self.assertFalse(finished.exists(), "detached fixture child finished too soon")
                    second = run("")
                    self.assertFalse(finished.exists(), "second run only passed after the detached child stopped")
                    self.assertEqual(second.returncode, 0, second.stdout)
                    summary = (root / "logs" / "test-parallel" / "summary.txt").read_text(encoding="utf-8")
                    self.assertIn("Упавших и зависших нет.", summary)
                finally:
                    (root / "helper-release").touch()
                    deadline = time.monotonic() + 5
                    while ready.exists() and not finished.exists() and time.monotonic() < deadline:
                        time.sleep(0.02)

    def test_same_checkout_rejects_overlap_without_replacing_live_reports(self):
        with tempfile.TemporaryDirectory(prefix="mc-shard-lock-") as directory:
            root = Path(directory)
            checkout = root / "checkout"
            scripts = checkout / "scripts"
            scripts.mkdir(parents=True)
            (checkout / ".build").mkdir()
            (checkout / "Package.swift").touch()
            driver = DRIVER.read_text(encoding="utf-8").replace("/tmp/mycoder-par", str(root / "parallel"))
            script = scripts / DRIVER.name
            script.write_text(driver, encoding="utf-8")
            watchdog = scripts / "test-watchdog.sh"
            watchdog.write_text(SAME_CHECKOUT_WATCHDOG, encoding="utf-8")
            watchdog.chmod(0o755)
            swift = root / "bin" / "swift"
            swift.parent.mkdir()
            swift.write_text(SWIFT, encoding="utf-8")
            swift.chmod(0o755)
            env = os.environ.copy()
            env.pop("PAR_IGNORE_LOCK", None)
            env.update(PATH=f"{swift.parent}:{env['PATH']}", SKIP_BUILD="1", SHARDS="1",
                       FIXTURE_SYNC=str(root))
            command = ["bash", str(script)]

            def additional(owner):
                return subprocess.run(
                    command, cwd=checkout, env={**env, "TEST_OWNER": owner}, text=True,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10,
                )

            first = subprocess.Popen(
                command, cwd=checkout, env={**env, "TEST_OWNER": "first"}, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            try:
                end = time.monotonic() + 10
                while not (root / "first-ready").exists() and first.poll() is None and time.monotonic() < end:
                    time.sleep(0.02)
                self.assertTrue((root / "first-ready").exists(), "first worker did not start")
                reports = checkout / "logs" / "test-parallel"
                live_log = reports / "live-first.log"
                self.assertTrue(live_log.is_file())
                second = additional("overlap")
                self.assertTrue(live_log.is_file(), "second run deleted the first run's live report")
                self.assertEqual(second.returncode, 1, second.stdout)
                self.assertIn("уже выполняется", second.stdout)
                self.assertNotIn("Список тестов", second.stdout)
                (root / "release-first").touch()
                output, _ = first.communicate(timeout=10)
                self.assertEqual(first.returncode, 0, output)
                self.assertTrue((reports / "summary.txt").is_file())
                later = additional("later")
                self.assertEqual(later.returncode, 0, later.stdout)
                self.assertTrue((reports / "summary.txt").is_file())
            finally:
                (root / "release-first").touch(exist_ok=True)
                if first.poll() is None:
                    first.communicate(timeout=15)


if __name__ == "__main__":
    unittest.main()
