#!/usr/bin/env python3
"""Measure book item 6.3 in a disposable macOS account or VM.

Run in that account (do not merely override HOME), in a separate checkout,
with no other myCoder or Swift test process running. Nothing is deleted to
obtain a green measurement.
"""

import argparse
from hashlib import sha256
import os
from pathlib import Path
import platform
import pwd
import subprocess
import sys
import time
from xml.etree import ElementTree

import verify_parallel_series as series_proof


PROOF_ERRORS = (ValueError, OSError, series_proof.Incomplete, ElementTree.ParseError,
                subprocess.SubprocessError, KeyboardInterrupt)
CLI_ERRORS = (KeyError,) + PROOF_ERRORS

PREFIX = "com.mycoder.tests"
ROOT = Path(__file__).resolve().parent.parent
RUNS = (
    ("обычный", ("scripts/run-tests-only.sh", "--all")),
    ("параллельный", ("scripts/test-parallel.sh",)),
)
OPT_INS = (
    "MYCODER_MANUAL_TESTS", "MYCODER_LIVE_TESTS", "MIMO_LIVE_TESTS",
    "MYCODER_LIVE_BROWSER", "MIMO_CLIPBOARD_PROBE", "MYCODER_SCOPED_TEST_TARGET",
    "MYCODER_INCREMENTAL_RELEASE", "SKIP_BUILD", "PAR_IGNORE_LOCK",
    "MYCODER_NATIVE_SERIES_ATTEMPT", "WATCHDOG_SWEEP_ORPHANS",
    "WATCHDOG_LOG", "WATCHDOG_STALL", "WATCHDOG_TIMEOUT",
    "OPENAI_COMPAT_API_KEY", "OPENAI_COMPAT_BASE_URL", "OPENAI_COMPAT_MODEL",
    # The native console case has its own runner and isolation contract.
    "MYCODER_QA_NATIVE_DIRECT_CONSOLE", "MYCODER_QA_FIXTURE_ROOT",
    # Keep database and report artifacts out of inherited directories.
    "MYCODER_TEST_TMP", "MYCODER_PROMPT_MEASURE_DIR", "KEEP_FAKE_SANDBOX",
    # Let both runners allocate private scratch space, even when invoked
    # from another test process with an inherited manifest or temporary root.
    "TMPDIR", "MYCODER_DEFAULTS_MANIFEST",
)


def matches_prefix(name):
    return name == PREFIX or name.startswith(PREFIX + ".")


def preference_residues(home):
    """Read domain names and plist names, never entire preference values."""
    library = home / "Library"
    preferences = library / "Preferences"
    folders = (preferences, preferences / "ByHost")
    for folder in (library, *folders):
        if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
            raise ValueError(f"Каталог настроек перенаправлен или повреждён: {folder}.")
    names = set()
    for folder in folders:
        try:
            for path in folder.iterdir():
                if path.suffix == ".plist":
                    if path.is_symlink():
                        raise ValueError(f"Файл настроек является ссылкой: {path.name}.")
                    names.add(path.stem)
        except FileNotFoundError:
            continue
    raw = subprocess.run(
        ["/usr/bin/defaults", "domains"], check=True, capture_output=True,
        text=True, timeout=10,
    ).stdout
    names.update(name.strip() for name in raw.split(","))
    return {name for name in names if matches_prefix(name)}


def validated_home(account_name):
    """Reject root, another user, or either home redirection."""
    if platform.system() != "Darwin":
        raise ValueError("Для этой проверки необходим macOS с реальным UserDefaults.")
    uid = os.getuid()
    if uid == 0 or os.geteuid() != uid:
        raise ValueError("Запустите проверку без sudo из отдельного пользователя macOS.")
    account = pwd.getpwuid(uid)
    expected = Path(account.pw_dir).resolve()
    if account.pw_name != account_name or not os.environ.get("HOME"):
        raise ValueError("Укажите короткое имя текущего отдельного пользователя macOS.")
    home = Path(os.environ["HOME"])
    if not home.is_absolute() or home.resolve() != expected:
        raise ValueError("Подмена HOME не изолирует cfprefsd. Войдите в отдельного пользователя.")
    # Foundation can use a separate home override. Do not let the Swift
    # runners or cleanup inspect a different profile than the verifier.
    fixed_home = os.environ.get("CFFIXED_USER_HOME")
    if fixed_home is not None:
        fixed = Path(fixed_home)
        if not fixed.is_absolute() or fixed.resolve() != expected:
            raise ValueError("CFFIXED_USER_HOME должен указывать на профиль текущего отдельного пользователя macOS.")
    return expected


def require_empty(label, names):
    if not names:
        print(f"{label}: 0 тестовых доменов.", flush=True)
        return
    preview = ", ".join(sorted(names)[:8])
    raise ValueError(f"{label}: тестовых доменов {len(names)} ({preview}). Ничего не удалено.")


def automatic_discovery(path):
    """The normal runner excludes manual targets; its compiled discovery does not."""
    discovered = [series_proof.SWIFT_LOCATION.sub(r"\1", line.strip())
                  for line in series_proof.lines(path) if line.strip()]
    if len(discovered) != len(set(discovered)):
        raise ValueError("Обнаружены повторяющиеся идентификаторы тестов.")
    automatic = sorted(item for item in discovered if not item.startswith("myCoderManualTests."))
    if not automatic:
        raise ValueError("Нет списка автоматических тестов.")
    return automatic


def inspect_normal(log, xunit, discovery):
    automatic = automatic_discovery(discovery)
    swift_plan = [item for item in automatic if "(" in item]
    xctest_plan = [item for item in automatic if "(" not in item]
    # SwiftPM can suffix Swift Testing output when both frameworks are enabled.
    suffixed = xunit.with_name(xunit.stem + "-swift-testing" + xunit.suffix)
    available = [path for path in (xunit, suffixed) if os.path.lexists(path)]
    if len(available) != 1:
        raise ValueError("Обычный прогон не сохранил однозначный отчёт xUnit Swift Testing.")
    swift_skipped = series_proof.check_xml(available[0], swift_plan)
    xctest_skipped = series_proof.check_xctest(log, xctest_plan)
    if len(swift_plan) <= len(swift_skipped) or len(xctest_plan) <= len(xctest_skipped):
        raise ValueError("Обычный прогон должен выполнить тесты в обеих библиотеках.")
    return {"automatic_count": len(automatic), "xctest": len(xctest_plan),
            "swift-testing": len(swift_plan), "skipped": len(swift_skipped) + len(xctest_skipped),
            "automatic_sha256": sha256("\n".join(automatic).encode()).hexdigest(),
            "evidence_sha256": {path.name: series_proof.file_digest(path)
                                for path in (log, available[0], discovery)}}


def execute_mode(root, archive, script, args, env):
    normal = script.endswith("run-tests-only.sh")
    started = time.monotonic()
    if normal:
        report = archive / "normal"
        report.mkdir()
        build = report / "build"
        xunit, log = report / "normal.xml", report / "normal.log"
        with log.open("xb") as output:
            code = subprocess.run([str(root / script), *args, "--scratch-path", str(build),
                                   "--xunit-output", str(xunit)], cwd=root, env=env,
                                  stdout=output, stderr=subprocess.STDOUT).returncode
        if code:
            raise ValueError(f"{script}: код выхода {code}; см. {log}.")
        discovery = report / "list.txt"
        with discovery.open("xb") as output, (report / "list.err").open("xb") as errors:
            subprocess.run(["swift", "test", "list", "--skip-build", "--scratch-path", str(build)],
                           cwd=root, env=env, stdout=output, stderr=errors, timeout=120, check=True)
        proof = inspect_normal(log, xunit, discovery)
    else:
        attempt = archive / "attempt-01"
        attempt.mkdir()
        code = series_proof.run_driver(
            root, attempt, {**env, "MYCODER_NATIVE_SERIES_ATTEMPT": f"{archive.name}/{attempt.name}"}
        )
        if code:
            raise ValueError(f"{script}: код выхода {code}; см. {attempt / 'driver.log'}.")
        report = attempt / "report"
        proof = series_proof.inspect_report(report)
        automatic = automatic_discovery(report / "list.txt")
        proof.update(automatic_count=len(automatic),
                     automatic_sha256=sha256("\n".join(automatic).encode()).hexdigest())
    return {**proof, "duration_seconds": round(time.monotonic() - started, 3)}


def verify(home, root, expected=None):
    """Verify native results and observe no test domains across either run."""
    root = root.resolve()
    # Preserve the hosted-Mac concurrency hint and runtime identity, but
    # never pass a provider credential or an unrecognized runner selector.
    accepted = series_proof.SAFE_ENV | {
        "GITHUB_ACTIONS", "RUNNER_OS", "RUNNER_ARCH", "RUNNER_ENVIRONMENT",
        "USER", "LOGNAME", "SHELL",
    }
    env = {key: value for key, value in os.environ.items() if key in accepted and key not in OPT_INS}
    env.update(WATCHDOG_SWEEP_ORPHANS="0", MIMO_TEST_MODE="1", GIT_ALLOW_PROTOCOL="file")
    revision = series_proof.command(["git", "rev-parse", "HEAD"], root, env)
    if expected is not None and (not series_proof.HEX_SHA.fullmatch(expected) or revision != expected):
        raise ValueError("HEAD не совпадает с ожидаемым полным SHA прогона.")
    series_proof.check_checkout(root, revision, env)
    host = series_proof.native_host(root, env)
    archive = series_proof.archive_root(root)
    result = {"kind": "test-defaults-isolation", "revision": revision, "host": host,
              "status": "incomplete", "runners": [], "preference_observations": []}
    print(f"Отчёты двух прогонов: {archive}", flush=True)
    try:
        inventory = None
        for label, (script, *args) in RUNS:
            before = preference_residues(home)
            observation = {"mode": label, "before_count": len(before), "after_counts": []}
            result["preference_observations"].append(observation)
            require_empty(f"До прогона ({label})", before)
            runner_error = None
            try:
                proof = execute_mode(root, archive, script, args, env)
            except PROOF_ERRORS as error:
                runner_error = error
                raise
            finally:
                try:
                    # cfprefsd may finish a write after the test process exits.
                    observed = set()
                    for sample in range(5):
                        if sample:
                            time.sleep(0.5)
                        names = preference_residues(home)
                        observation["after_counts"].append(len(names))
                        observed.update(names)
                    require_empty(f"После прогона ({label})", observed)
                except PROOF_ERRORS as error:
                    if runner_error is not None:
                        raise ValueError(f"{runner_error or 'прервано'}; проверка настроек: {error}") from runner_error
                    raise
            series_proof.check_checkout(root, revision, env)
            if series_proof.native_host(root, env) != host:
                raise ValueError("Среда или версия Swift изменилась между проверками.")
            if inventory is None:
                inventory = proof["automatic_sha256"]
            if proof["automatic_sha256"] != inventory:
                raise ValueError("Набор автоматических тестов двух прогонов различается.")
            result["runners"].append({"mode": label, **proof})
            print(f"{label}: подтверждены {proof['automatic_count']} автоматических тестов; "
                  f"снимок {proof['automatic_sha256']}.", flush=True)
        normal = archive / "normal"
        final_normal = inspect_normal(normal / "normal.log", normal / "normal.xml", normal / "list.txt")
        if final_normal["evidence_sha256"] != result["runners"][0]["evidence_sha256"]:
            raise ValueError("Архив обычного прогона изменился после проверки.")
        final_parallel = series_proof.inspect_report(archive / "attempt-01/report")
        if final_parallel["evidence_sha256"] != result["runners"][1]["evidence_sha256"]:
            raise ValueError("Архив параллельного прогона изменился после проверки.")
        series_proof.check_checkout(root, revision, env)
        result["status"] = "passed"
    except PROOF_ERRORS as error:
        result["reason"] = str(error) or "прервано"
        raise
    finally:
        series_proof.write_receipt(archive / "test-defaults-result.json", result)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--isolated-profile", required=True, metavar="SHORT_NAME",
        help="короткое имя текущего одноразового пользователя macOS",
    )
    parser.add_argument("--sha", help="ожидаемый полный SHA прогона")
    args = parser.parse_args(argv)
    try:
        verify(validated_home(args.isolated_profile), ROOT, args.sha)
    except CLI_ERRORS as error:
        print(f"Проверка изоляции не пройдена: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
