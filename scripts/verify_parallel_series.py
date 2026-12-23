#!/usr/bin/env python3
"""Archive one full native test-parallel.sh run at one exact revision.

Run in an isolated macOS checkout and test account:
    python3 scripts/verify_parallel_series.py --sha "$(git rev-parse HEAD)"

The private archive retains the build cache and unmodified raw reports.
A failed, timed-out or interrupted run is incomplete; it is not retried.
"""
import argparse
from collections import Counter
from datetime import datetime, timezone
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from uuid import uuid4
from xml.etree import ElementTree


ATTEMPTS = 1
ATTEMPT_SECONDS = 3600
HEX_SHA = re.compile(r"[0-9a-f]{40}")
CHUNK_FILE = re.compile(r"chunk-([0-9]{4})\.count")
SWIFT_LOCATION = re.compile(r"(\([^()\s/]*\))/[^\r\n]+\.swift:[1-9]\d*:[1-9]\d*$")
FRAMEWORKS = {"swift-testing", "xctest"}
NATIVE_FEED = "myCoderTests.ChatFeedBodyIsolationTests/"
# SwiftPM reads these inputs even if they are Git-ignored. Keep the
# project and vendored package boundaries aligned with diff-coverage.sh.
# Build and report directories are outside these paths.
SWIFTPM_INPUT_PATHS = (
    ":(top,glob,icase)myCoder/**/*.swift",
    ":(top,glob,icase)Package*.swift",
    ":(top,glob,icase)vendor/SQLite.swift/Package*.swift",
    ":(top,glob,icase)vendor/SQLite.swift/Sources/SQLite/**/*.swift",
)
XC_START = re.compile(r"^Test Case '(.+?)' started(?:\.| at .+)$")
XC_END = re.compile(r"^Test Case '(.+?)' (passed|failed|skipped) \(([0-9.]+) seconds\)")
# Do not inherit live-provider flags, keys, debug fixtures or build bypasses.
SAFE_ENV = {
    "PATH", "HOME", "CFFIXED_USER_HOME", "TMPDIR", "LANG", "LC_ALL", "DEVELOPER_DIR",
    "SHARDS", "STALL", "TIMEOUT",
}
# Reproduce the ordinary hosted ARM runner's Swift Testing admission policy.
# Only forward these four fixed values together, not arbitrary CI variables.
GITHUB_MACOS_ARM = {
    "GITHUB_ACTIONS": "true", "RUNNER_OS": "macOS", "RUNNER_ARCH": "ARM64",
    "RUNNER_ENVIRONMENT": "github-hosted",
}


class Incomplete(RuntimeError):
    """Evidence is insufficient to verify the series."""


def now():
    return datetime.now(timezone.utc).isoformat()


def archive_root(root):
    """Create one log directory, without following existing links or reusing evidence."""
    parent = root
    for part in ("logs", "test-parallel-series"):
        parent /= part
        parent.mkdir(exist_ok=True)
        if not parent.is_dir() or parent.is_symlink():
            raise Incomplete(f"unsafe archive directory: {parent}")
    series = parent / uuid4().hex
    series.mkdir(mode=0o700)
    return series


def write_receipt(path, value):
    """Atomically expose the latest receipt in this private archive."""
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", delete=False,
                                     dir=path.parent, prefix=f".{path.name}.") as stream:
        temporary = Path(stream.name)
        try:
            json.dump(value, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
            stream.flush()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)

def command(args, root, env, *, text=True):
    return subprocess.run(args, cwd=root, env=env, check=True, text=text,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30).stdout.strip()


def check_checkout(root, expected, env):
    actual_root = Path(command(["git", "rev-parse", "--show-toplevel"], root, env)).resolve()
    actual = command(["git", "rev-parse", "HEAD"], root, env)
    if actual_root != root or actual != expected:
        raise Incomplete(f"wrong checkout or revision: expected {expected}, found {actual}")
    status = command(["git", "status", "--porcelain=v1", "--untracked-files=all"], root, env)
    if status:
        raise Incomplete("checkout is not clean")
    # A clean status can hide changes to tracked compiler input. Git marks
    # skip-worktree S and lowercases the tag for assume-unchanged under -v.
    # NUL framing keeps unusual paths from looking like status records.
    indexed = command(["git", "ls-files", "--cached", "-v", "-z", "--", *SWIFTPM_INPUT_PATHS],
                      root, env, text=False)
    if any(re.match(rb"[a-zS] ", row) for row in indexed.split(b"\0")):
        raise Incomplete("Git index flags hide SwiftPM inputs from checkout verification")
    ignored = command(["git", "ls-files", "--others", "--ignored", "--exclude-standard",
                       "--", *SWIFTPM_INPUT_PATHS], root, env)
    if ignored:
        raise Incomplete("ignored SwiftPM input is outside the committed checkout")
    if not command(["git", "check-ignore", "logs/test-parallel-series/"], root, env):
        raise Incomplete("series archive must be ignored by git")


def native_host(root, env):
    if platform.system() != "Darwin":
        raise Incomplete("native test receipt is macOS-only")
    binary = shutil.which("swift", path=env.get("PATH"))
    if not binary:
        raise Incomplete("Swift is unavailable")
    version = command([binary, "--version"], root, env)
    if not version.startswith("Apple Swift version ") or "apple-macosx" not in version:
        raise Incomplete("expected the native Apple Swift toolchain")
    return {"macos": platform.mac_ver()[0], "architecture": platform.machine(),
            "swift": version, "swift_path": binary, "logical_cpus": os.cpu_count()}


def require_file(path, *, nonempty=True):
    if path.is_symlink() or not path.is_file() or (nonempty and path.stat().st_size == 0):
        raise Incomplete(f"missing or invalid evidence: {path.name}")
    return path


def lines(path):
    return require_file(path).read_text(encoding="utf-8").splitlines()


def check_xml(path, expected):
    # The driver already validates detail and counters before exit 0.
    # Verify the archived XML, not just the summary or the fact it exists.
    report = ElementTree.parse(require_file(path)).getroot()
    if report.tag != "testsuites" or len(report) != 1:
        raise Incomplete(f"invalid xUnit root: {path.name}")
    suite = report[0]
    if (suite.tag, suite.get("name"), suite.get("failures"), suite.get("errors")) != (
            "testsuite", "TestResults", "0", "0"):
        raise Incomplete(f"invalid xUnit summary: {path.name}")
    actual = Counter()
    skipped = set()
    for case in suite:
        classname = case.get("classname", "")
        owner = classname.split(".")
        name = case.get("name")
        if case.tag != "testcase" or not all(owner) or "/" in classname or not name or "/" in name:
            raise Incomplete(f"invalid xUnit case: {path.name}")
        identity = owner[0] + "." + "/".join([*owner[1:], name])
        actual[identity] += 1
        tags = [child.tag for child in case]
        if tags == ["skipped"] and len(case[0]) == 0:
            # Swift Testing writes time only for a case that has ended.
            if "time" in case.attrib:
                raise Incomplete(f"skipped xUnit case has an end time: {identity}")
            skipped.add(identity)
        else:
            try:
                duration = float(case.get("time", "nan"))
            except ValueError:
                duration = math.nan
            if tags or not math.isfinite(duration) or duration < 0:
                raise Incomplete(f"unfinished or failed xUnit case: {identity}")
    if actual != Counter(expected) or (
            suite.get("tests"), suite.get("skipped")) != (str(len(expected) - len(skipped)), str(len(skipped))):
        raise Incomplete(f"xUnit and test plan differ: {path.name}")
    return skipped


def check_xctest(path, expected):
    """Recheck native XCTest starts and completions against its exact shard plan."""
    identities = {test_id.replace("/", "."): test_id for test_id in expected}
    started, completed = set(), set()
    skipped = set()
    for line in lines(path):
        match = XC_START.match(line) or XC_END.match(line)
        if not match:
            continue
        name = match[1]
        if name.startswith("-[") and name.endswith("]"):
            name = name[2:-1].replace(" ", ".")
        identity = identities.get(name)
        if not identity:
            raise Incomplete(f"unexpected XCTest identity: {name}")
        if len(match.groups()) == 1:
            if identity in started:
                raise Incomplete(f"duplicate XCTest start: {name}")
            started.add(identity)
        else:
            if identity not in started or identity in completed or match[2] == "failed":
                raise Incomplete(f"incomplete or failed XCTest: {name}")
            try:
                duration = float(match[3])
            except ValueError:
                duration = math.nan
            if not math.isfinite(duration):
                raise Incomplete(f"invalid XCTest duration: {name}")
            completed.add(identity)
            if match[2] == "skipped":
                skipped.add(identity)
    if set(expected) != started or started != completed:
        raise Incomplete(f"XCTest and test plan differ: {path.name}")
    return skipped


def canonical_filter(plan):
    # Match the planner's exact group boundaries and ordering, including
    # global Swift Testing functions and anchored module names.
    groups = dict.fromkeys(value.split("/", 1)[0] + ("/" if "/" in value else "") for value in plan)
    return "|".join("^" + re.escape(item) + ("" if item.endswith("/") else r"(?:/|$)")
                    for item in groups)


def file_digest(path):
    digest = sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def check_watchdog(report, stem, worker, kind, selector, *, isolated=False):
    path = report / (stem + ".log")
    watchdog = lines(report / (stem + ".watchdog"))
    framework = "--disable-xctest" if kind == "swift-testing" else "--disable-swift-testing"
    command_tail = f" {framework} --disable-sandbox --filter {selector}"
    if isolated:
        command_tail += " --no-parallel"
    if kind == "swift-testing":
        command_tail += f" --xunit-output {report / (stem + '.xml')}"
    start_prefix = r"watchdog: start pid=[1-9][0-9]* timeout=[0-9]+s stall=[0-9]+s log="
    private_build = rf"/tmp/mycoder-par\.[A-Za-z0-9]+/{worker}/build"
    start = (start_prefix + re.escape(f"{path} cmd: swift test --skip-build --scratch-path=")
             + private_build + re.escape(command_tail))
    digests = ["watchdog: child-log-sha256 " + file_digest(path)]
    if kind == "swift-testing":
        xml = require_file(report / (stem + ".xml"))
        digests.append("watchdog: child-xunit-sha256 " + file_digest(xml))
    if (len(watchdog) != len(digests) + 3
            or watchdog[0] != "watchdog: orphan sweep disabled (isolated process group)"
            or not re.fullmatch(start, watchdog[1])
            or watchdog[2:-1] != digests
            or not re.fullmatch(r"watchdog: command exited code=0 elapsed=[0-9]+s", watchdog[-1])):
        raise Incomplete(f"invalid or mismatched watchdog receipt: {stem}")


def inspect_report(report):
    """Cross-check success, census and every raw shard receipt after driver exit."""
    if report.is_symlink() or not report.is_dir():
        raise Incomplete("no report directory")
    required = [require_file(report / "build.log"), require_file(report / "list.txt"),
                require_file(report / "list.err", nonempty=False), require_file(report / "summary.txt")]
    if "Упавших и зависших нет." not in lines(required[-1]):
        raise Incomplete("driver summary does not certify a complete pass")
    discovered = [SWIFT_LOCATION.sub(r"\1", line.strip()) for line in lines(report / "list.txt") if line.strip()]
    if len(discovered) != len(set(discovered)) or not discovered:
        raise Incomplete("invalid or empty discovery")
    count_files = sorted(report.glob("chunk-*.count"))
    claimed, queue = report / "claimed", report / "queue"
    if any(path.is_symlink() or not path.is_dir() for path in (claimed, queue)) or any(queue.iterdir()):
        raise Incomplete("unclaimed shard or missing queue receipts")
    if not count_files or any(not CHUNK_FILE.fullmatch(path.name) for path in count_files):
        raise Incomplete("invalid shard plan")
    expected_claims = {CHUNK_FILE.fullmatch(path.name)[1] for path in count_files}
    if {path.name for path in claimed.iterdir()} != expected_claims:
        raise Incomplete("planned and claimed shards differ")
    if list(report.glob("chunk-*.first.*")):
        raise Incomplete("a retry cannot certify the first attempt")
    result = {"shards": len(count_files), "xctest": 0, "swift-testing": 0,
              "xctest_skipped": 0, "swift_testing_skipped": 0}
    planned = []
    skipped = set()
    markers = set(report.glob("chunk-*.isolated"))
    isolated_run = None
    ordinary_workers = set()
    last_ordinary_end = 0
    for count_file in count_files:
        chunk = CHUNK_FILE.fullmatch(count_file.name)[1]
        stem = f"chunk-{chunk}"
        required.extend(require_file(report / f"{stem}.{suffix}")
                        for suffix in ("count", "ids", "exit", "time", "log", "watchdog"))
        claim = claimed / chunk
        required.append(require_file(claim))
        kind, *filters = lines(claim)
        plan = lines(report / (stem + ".ids"))
        if kind not in FRAMEWORKS or len(filters) != 1 or not filters[0] or not plan:
            raise Incomplete(f"invalid claim: {chunk}")
        if lines(count_file) != [str(len(plan))] or any(("(" in x) != (kind == "swift-testing") for x in plan):
            raise Incomplete(f"invalid test IDs: {chunk}")
        if filters[0] != canonical_filter(plan):
            raise Incomplete(f"claim filter does not match plan: {chunk}")
        exit_code, = lines(report / (stem + ".exit"))
        if exit_code != "0":
            raise Incomplete(f"shard {chunk} exited {exit_code}" + (" (watchdog)" if exit_code == "124" else ""))
        timing = require_file(report / (stem + ".time")).read_text(encoding="utf-8").split()
        if (len(timing) != 3 or any(not value.isdecimal() for value in timing)
                or int(timing[0]) < 1 or int(timing[2]) < int(timing[1])):
            raise Incomplete(f"invalid timing: {chunk}")
        worker, started, finished = map(int, timing)
        marker = report / (stem + ".isolated")
        isolated = any(identity.startswith(NATIVE_FEED) for identity in plan)
        if isolated:
            if (isolated_run is not None or kind != "swift-testing"
                    or not all(identity.startswith(NATIVE_FEED) for identity in plan)
                    or marker not in markers or lines(marker) != ["native UI"]):
                raise Incomplete(f"invalid or missing isolated native feed shard: {stem}")
            isolated_run = worker, started
            required.append(marker)
            markers.remove(marker)
        else:
            ordinary_workers.add(worker)
            last_ordinary_end = max(last_ordinary_end, finished)
        check_watchdog(report, stem, worker, kind, filters[0], isolated=isolated)
        if kind == "swift-testing":
            path = report / (stem + ".xml")
            skipped_here = check_xml(path, plan)
            if isolated and skipped_here:
                raise Incomplete(f"isolated native feed test was skipped: {stem}")
            result["swift_testing_skipped"] += len(skipped_here)
            required.append(path)
        else:
            skipped_here = check_xctest(report / (stem + ".log"), plan)
            result["xctest_skipped"] += len(skipped_here)
        skipped.update(skipped_here)
        planned.extend(plan)
        result[kind] += len(plan)
    if markers:
        raise Incomplete("unexpected isolated shard marker")
    if isolated_run is not None:
        worker, started = isolated_run
        # Receipts use whole seconds. The post-join worker may start in the
        # same second as the last ordinary shard, but never before it.
        if worker in ordinary_workers or started < last_ordinary_end:
            raise Incomplete("isolated native feed shard did not follow ordinary workers")
    if Counter(discovered) != Counter(planned) or not all(result[kind] for kind in FRAMEWORKS):
        raise Incomplete("full discovery must match the shard plan in both frameworks")
    if result["xctest"] == result["xctest_skipped"] or result["swift-testing"] == result["swift_testing_skipped"]:
        raise Incomplete("both frameworks must execute tests, not just skip them")
    result["census_sha256"] = sha256("\n".join(sorted(discovered)).encode()).hexdigest()
    result["skipped_sha256"] = sha256("\n".join(sorted(skipped)).encode()).hexdigest()
    result["evidence_sha256"] = {str(file.relative_to(report)): file_digest(file)
                                 for file in sorted(required)}
    return result


def recheck_archive(series, attempts):
    """Do not certify an earlier attempt whose persisted evidence disappeared or changed."""
    for attempt in attempts:
        directory = series / f"attempt-{attempt['number']:02d}"
        report = directory / "report"
        if directory.is_symlink() or report.is_symlink() or not report.is_dir():
            raise Incomplete(f"lost attempt archive: {directory.name}")
        persisted = json.loads(require_file(directory / "result.json").read_text(encoding="utf-8"))
        if persisted != attempt:
            raise Incomplete(f"attempt receipt changed: {directory.name}")
        try:
            hashes = inspect_report(report)["evidence_sha256"]
        except (Incomplete, OSError, ValueError, ElementTree.ParseError) as error:
            raise Incomplete(f"attempt evidence changed: {directory.name}: {error}") from error
        if hashes != attempt["evidence_sha256"]:
            raise Incomplete(f"attempt evidence changed: {directory.name}")

def run_driver(root, attempt, child_env):
    """Timeout/interruption signal only the new process group that this attempt owns."""
    with (attempt / "driver.log").open("xb") as log:
        process = subprocess.Popen(["bash", str(root / "scripts/test-parallel.sh")],
                                   cwd=root, env=child_env, stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            return process.wait(timeout=ATTEMPT_SECONDS)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                os.killpg(process.pid, signal.SIGTERM)
                process.wait(timeout=10)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                pass
            finally:
                # The shell can exit before its workers; terminate only this group.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
            raise


def execute_series(root, expected, *, host_probe=native_host, driver=run_driver):
    root = root.resolve()
    env = {key: value for key, value in os.environ.items() if key in SAFE_ENV}
    hosted_arm = all(os.environ.get(key) == value for key, value in GITHUB_MACOS_ARM.items())
    if hosted_arm:
        env.update(GITHUB_MACOS_ARM)
    env.update(MIMO_TEST_MODE="1", GIT_ALLOW_PROTOCOL="file")
    series = archive_root(root)
    result_path = series / "result.json"
    result = {"schema": 1, "revision": expected, "expected_attempts": ATTEMPTS, "started_at": now(),
              "status": "running", "attempts": [],
              "runner_profile": "github-hosted-macos-arm64" if hosted_arm else "native-default",
              "runner_limits": {key: env.get(key) for key in ("SHARDS", "STALL", "TIMEOUT")}}
    try:
        write_receipt(result_path, result)
        check_checkout(root, expected, env)
        result["host"] = host_probe(root, env)
        write_receipt(result_path, result)
        original_census = None
        for number in range(1, ATTEMPTS + 1):
            check_checkout(root, expected, env)
            attempt = series / f"attempt-{number:02d}"
            attempt.mkdir(mode=0o700)
            record = {"number": number, "started_at": now(), "status": "running",
                      "start_load": list(os.getloadavg())}
            result["attempts"].append(record)
            started = time.monotonic()
            try:
                write_receipt(result_path, result)
                code = driver(root, attempt, {**env, "MYCODER_NATIVE_SERIES_ATTEMPT":
                                              f"{series.name}/{attempt.name}"})
                record["driver_exit"] = code
                if code != 0:
                    # Keep the original per-shard timeout/exit and other logs in this attempt.
                    report = attempt / "report"
                    record["watchdog_timeouts"] = sum(
                        not item.is_symlink() and item.read_bytes().strip() == b"124"
                        for item in report.glob("chunk-*.exit") if item.is_file()
                    )
                    raise Incomplete(f"attempt {number} driver exited {code}")
                proof = inspect_report(attempt / "report")
                record.update(proof)
                census = (proof["census_sha256"], proof["skipped_sha256"])
                if original_census is None:
                    original_census = census
                if census != original_census:
                    raise Incomplete("test discovery or skipped cases changed between attempts")
                check_checkout(root, expected, env)
                if host_probe(root, env) != result["host"]:
                    raise Incomplete("native toolchain or host changed during the series")
                record["status"] = "passed"
            finally:
                record["duration_seconds"] = round(time.monotonic() - started, 3)
                record["end_load"] = list(os.getloadavg())
                record["finished_at"] = now()
                if record["status"] != "passed":
                    record["status"] = "incomplete"
                write_receipt(attempt / "result.json", record)
                write_receipt(result_path, result)
        recheck_archive(series, result["attempts"])
        check_checkout(root, expected, env)
        result["status"] = "passed"
    except (Incomplete, OSError, ValueError, subprocess.SubprocessError,
            ElementTree.ParseError, KeyboardInterrupt) as error:
        result["status"] = "incomplete"
        result["reason"] = str(error) or "interrupted"
    finally:
        result["finished_at"] = now()
        # SIGKILL cannot be recorded; an unfinished receipt stays non-passing.
        write_receipt(result_path, result)
    return result_path, result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sha", required=True, help="exact 40-character HEAD revision")
    args = parser.parse_args()
    if not HEX_SHA.fullmatch(args.sha):
        parser.error("--sha must be a complete lowercase commit SHA")

    def interrupted(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    try:
        receipt, result = execute_series(Path(__file__).resolve().parent.parent, args.sha)
    except (Incomplete, OSError, KeyboardInterrupt) as error:
        print(f"Native test series did not finish: {error}", file=sys.stderr)
        return 1
    print(f"{result['status']}: {receipt}")
    if result["status"] != "passed":
        print(result["reason"], file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
