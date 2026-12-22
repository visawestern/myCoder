#!/usr/bin/env python3
"""Measure book item 6.3 in a disposable macOS account or VM.

Run in that account (do not merely override HOME), in a separate checkout,
with no other myCoder or Swift test process running. Nothing is deleted to
obtain a green measurement.
"""

import argparse
import os
from pathlib import Path
import platform
import pwd
import subprocess
import sys
import time


PREFIX = "com.mycoder.tests"
ROOT = Path(__file__).resolve().parent.parent
RUNS = (
    ("обычный", ("scripts/run-tests-only.sh", "--all")),
    ("параллельный", ("scripts/test-parallel.sh",)),
)
OPT_INS = (
    "MYCODER_MANUAL_TESTS", "MYCODER_LIVE_TESTS", "MIMO_LIVE_TESTS",
    "MYCODER_LIVE_BROWSER", "MIMO_CLIPBOARD_PROBE", "MYCODER_SCOPED_TEST_TARGET",
    "MYCODER_INCREMENTAL_RELEASE", "SKIP_BUILD",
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
    raw = subprocess.run(
        ["/usr/bin/defaults", "domains"], check=True, capture_output=True,
        text=True, timeout=10,
    ).stdout
    names = {name.strip() for name in raw.split(",")}
    preferences = home / "Library" / "Preferences"
    for folder in (preferences, preferences / "ByHost"):
        try:
            names.update(path.stem for path in folder.iterdir() if path.suffix == ".plist")
        except FileNotFoundError:
            continue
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


def verify(home, root):
    """Check both public runners; do not mistake test failure for clean success."""
    env = {key: value for key, value in os.environ.items() if key not in OPT_INS}
    for label, (script, *args) in RUNS:
        require_empty(f"До прогона ({label})", preference_residues(home))
        result = subprocess.run([str(root / script), *args], cwd=root, env=env)
        # A daemon may finish writing preferences after the test process exits.
        # Sample all five observations over 2 s, rather than accepting a single
        # immediately empty view. An observed residue is never auto-removed.
        observed = set()
        for sample in range(5):
            if sample:
                time.sleep(0.5)
            observed.update(preference_residues(home))
        require_empty(f"После прогона ({label})", observed)
        if result.returncode:
            raise ValueError(f"{script}: код выхода {result.returncode}; полный прогон не подтверждён.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--isolated-profile", required=True, metavar="SHORT_NAME",
        help="короткое имя текущего одноразового пользователя macOS",
    )
    args = parser.parse_args(argv)
    try:
        verify(validated_home(args.isolated_profile), ROOT)
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Проверка изоляции не пройдена: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
