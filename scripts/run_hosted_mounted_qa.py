"""Optional mounted UI evidence from a fresh GitHub-hosted macOS job only."""

from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import pwd
import re
import signal
import subprocess
import sys
import tempfile

from test_native_acceptance_report import VERIFIER
from verify_parallel_series import SWIFT_LOCATION


ROOT = Path(__file__).resolve().parents[1]
VISUAL_GEOMETRY_SUITE = (
    "NativeHostedVisualGeometryTests", "MYCODER_QA_NATIVE_HOSTED_VISUAL_GEOMETRY",
    ("journalPresentationFloatsWithExplicitAppearance()",),
)
SUITES = (
    ("NativeContextAssemblyOverlayTests", "MYCODER_QA_NATIVE_CONTEXT_GEOMETRY",
     ("journalViewportFloatsWithoutMovingComposer()",)),
    ("NativeSidebarChatRowMenuTests", "MYCODER_QA_NATIVE_SIDEBAR_MENU",
     ("menusReachPaddingAndBlankSpace(width:)", "routesSafeMenuItems()")),
    VISUAL_GEOMETRY_SUITE,
)
HOSTED_CONTEXT = {
    "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "push",
    "GITHUB_REF": "refs/heads/main", "RUNNER_OS": "macOS",
    "RUNNER_ENVIRONMENT": "github-hosted",
}
SAFE_INHERIT = ("CFFIXED_USER_HOME", "DEVELOPER_DIR", "LANG", "LC_ALL")
SWIFT = ("/usr/bin/swift", "test")
SWIFT_FLAGS = ("--skip-build", "--disable-xctest", "--disable-automatic-resolution")


def hosted_identity(environment, *, system, real_uid, effective_uid, login_lookup):
    if system != "Darwin" or any(environment.get(key) != value for key, value in HOSTED_CONTEXT.items()):
        raise ValueError("Mounted suites require a GitHub-hosted macOS main push")
    if real_uid == 0 or real_uid != effective_uid:
        raise ValueError("Mounted suites require the real non-root runner account")
    revision = environment.get("GITHUB_SHA", "")
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("Missing exact hosted revision")
    login = login_lookup(real_uid)
    home = Path(login.pw_dir)
    shell_home = Path(environment.get("HOME", ""))
    if not login.pw_name or not home.is_absolute() or not shell_home.is_absolute():
        raise ValueError("Missing POSIX account or shell home")
    home = home.resolve(strict=True)
    if not home.is_dir() or shell_home.resolve(strict=True) != home:
        raise ValueError("HOME must be the current POSIX account's actual directory")
    if "CFFIXED_USER_HOME" in environment:
        fixed = Path(environment["CFFIXED_USER_HOME"])
        if not fixed.is_absolute() or fixed.resolve(strict=True) != home:
            raise ValueError("CFFIXED_USER_HOME must not redirect the runner account")
    return login.pw_name, home, revision


def child_environment(environment, account, home, fixture, work, opt_in):
    # Construct a fresh environment. Never inherit provider tokens, arbitrary
    # opt-ins, or the scroll suite's stricter private-home switch.
    return {
        **{key: environment[key] for key in SAFE_INHERIT if key in environment},
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": environment["HOME"],
        "USER": account, "LOGNAME": account, "MIMO_TEST_MODE": "1",
        "GIT_ALLOW_PROTOCOL": "file", "TMPDIR": str(work) + "/",
        "MYCODER_TEST_TMP": str(work), "MYCODER_DEFAULTS_MANIFEST": str(work),
        "MYCODER_QA_ISOLATED_ACCOUNT": account, "MYCODER_QA_ISOLATED_HOME": str(home),
        "MYCODER_QA_FIXTURE_ROOT": str(fixture), opt_in: "1",
    }


def hosted_geometry_metadata(environment, revision, suite, opt_in):
    # Only the immutable visual scope gets this attestation. Its sibling
    # uses the existing full mounted host check, with no new bypass switch.
    geometry, geometry_opt_in, _ = VISUAL_GEOMETRY_SUITE
    if (suite, opt_in) != (geometry, geometry_opt_in):
        return {}
    if (any(environment.get(key) != value for key, value in HOSTED_CONTEXT.items())
            or environment.get("GITHUB_SHA") != revision
            or not re.fullmatch(r"[0-9a-f]{40}", revision)):
        return {}
    return {**HOSTED_CONTEXT, "MYCODER_QA_HOSTED_GEOMETRY_REVISION": revision}


def verify_discovery(text, suite, methods):
    prefix = f"myCoderTests.{suite}/"
    expected = Counter(prefix + method for method in methods)
    discovered = Counter(SWIFT_LOCATION.sub(r"\1", line.strip())
                         for line in text.splitlines() if line.strip().startswith(prefix))
    if discovered != expected:
        raise ValueError(f"{suite}: fixed test census differs: missing={list((expected - discovered).elements())}, "
                         f"extra={list((discovered - expected).elements())}")


def verify_suite(discovery, report, suite, methods, env):
    verify_discovery(discovery.read_text(encoding="utf-8"), suite, methods)
    if report.is_symlink() or not report.is_file():
        raise ValueError(f"{suite}: fresh xUnit result is missing")
    # Same verifier used by the existing focused CI and local native gate.
    subprocess.run([sys.executable, "-B", "-c", VERIFIER, discovery, report, suite],
                   env=env, check=True, timeout=30)


def run_swift(arguments, env, log_path, error_path=None):
    with log_path.open("xb") as log:
        if error_path:
            with error_path.open("xb") as errors:
                run_swift_process(arguments, env, log, errors)
        else:
            run_swift_process(arguments, env, log, subprocess.STDOUT)


def run_swift_process(arguments, env, log, errors):
    # Terminate only this invocation and its own descendants before removing
    # their temporary directories. No process-wide or system-wide sweep.
    with subprocess.Popen(arguments, cwd=ROOT, env=env, stdout=log, stderr=errors,
                          start_new_session=True) as process:
        try:
            result = process.wait(timeout=120)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            raise
    if result:
        raise subprocess.CalledProcessError(result, arguments)


def finish_defaults(work, env, out):
    if any(work.glob("com.mycoder.tests.*")):
        with (out / "defaults-cleanup.log").open("xb") as log:
            subprocess.run([sys.executable, "-B", str(ROOT / "scripts/finish_test_defaults.py"), str(work)],
                           env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=55)


def publish_receipt(path, values):
    # Complete the file first, then create a second name for that inode
    # atomically. An existing file, a symlink, or a concurrent writer is
    # never replaced. Raw discovery, logs and xUnit are not edited.
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                         prefix=".accepted-", delete=False) as stream:
            temporary = Path(stream.name)
            json.dump(values, stream, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def run_suite(out, environment, account, home, revision, suite, opt_in, methods):
    out.mkdir(mode=0o700)
    discovery, report = out / "discovered.txt", out / "focused.xml"
    with tempfile.TemporaryDirectory(prefix="mycoder-mounted-", dir="/private/tmp") as temp:
        fixture = Path(temp)
        work = fixture / "tmp"
        work.mkdir(mode=0o700)
        env = child_environment(environment, account, home, fixture, work, opt_in)
        env.update(hosted_geometry_metadata(environment, revision, suite, opt_in))
        try:
            run_swift((*SWIFT, "list", *SWIFT_FLAGS), env, discovery, out / "discovery.log")
            # Fail before running an empty, duplicate or widened selection.
            verify_discovery(discovery.read_text(encoding="utf-8"), suite, methods)
            run_swift((*SWIFT, *SWIFT_FLAGS, "--no-parallel", "--filter", f"^myCoderTests[.]{suite}/",
                       "--xunit-output", str(report)), env, out / "focused.log")
            verify_suite(discovery, report, suite, methods, env)
            digests = {path.name: sha256(path.read_bytes()).hexdigest() for path in (discovery, report)}
        finally:
            finish_defaults(work, env, out)

    # xUnit alone cannot prove that Swift exited 0 or that cleanup finished.
    # Both the cleanup command and the private temp removal succeeded here.
    for path in (discovery, report):
        if path.is_symlink() or sha256(path.read_bytes()).hexdigest() != digests[path.name]:
            raise ValueError(f"{suite}: verified evidence changed during cleanup")
    publish_receipt(out / "accepted.json", {
        "schema": 1, "revision": revision, "suite": suite,
        "method_ids": [f"myCoderTests.{suite}/{method}" for method in methods],
        "sha256": digests,
    })


def main():
    environment = os.environ
    account, home, revision = hosted_identity(
        environment, system=platform.system(), real_uid=os.getuid(), effective_uid=os.geteuid(),
        login_lookup=pwd.getpwuid,
    )
    actual = subprocess.run(["/usr/bin/git", "rev-parse", "HEAD"], cwd=ROOT,
                            env={"PATH": "/usr/bin:/bin"}, capture_output=True,
                            text=True, check=True, timeout=15).stdout.strip()
    if actual != revision:
        raise ValueError("Mounted test checkout is not the current hosted revision")
    logs = ROOT / "logs"
    native = logs / "native-acceptance"
    if any(path.is_symlink() or not path.is_dir() for path in (logs, native)):
        raise ValueError("Expected the existing native build report directory")
    out = native / "mounted-ui"
    out.mkdir(mode=0o700)
    (out / "revision.txt").write_text(revision + "\n", encoding="utf-8")
    failures = []
    for suite, opt_in, methods in SUITES:
        try:
            run_suite(out / suite, environment, account, home, revision, suite, opt_in, methods)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            failures.append(suite)
            print(f"{suite}: no accepted mounted evidence ({error})", file=sys.stderr, flush=True)
    if failures:
        raise SystemExit("Mounted QA did not pass: " + ", ".join(failures))


def terminate(signum, frame):
    # Convert the runner's ordinary SIGTERM into the same owned-process
    # cleanup path as a keyboard interrupt. Unfinished suites cannot publish.
    raise KeyboardInterrupt


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, terminate)
    try:
        main()
    except KeyboardInterrupt:
        raise SystemExit("Mounted QA interrupted; unfinished suites were not accepted") from None
