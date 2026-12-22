"""Run the same focused native suites and exact report check as the macOS workflow."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from test_native_acceptance_report import VERIFIER

SUITES = ("ChatFeedBodyIsolationTests", "ProviderHealthDotNativeTests",
          "AppWindowRegistrationTests", "WindowPasteMenuTests")


def main(out):
    discovery = out / "discovered.txt"
    report = out / "focused.xml"
    # A runner that exits successfully without writing XML must never
    # attest a previous invocation's results.
    report.unlink(missing_ok=True)
    swift = ["swift", "test"]
    flags = ["--disable-sandbox", "--skip-build", "--disable-xctest"]
    with tempfile.TemporaryDirectory(prefix="mycoder-native-") as scratch:
        env = dict(os.environ, MIMO_TEST_MODE="1", TMPDIR=scratch + "/",
                   MYCODER_TEST_TMP=scratch, MYCODER_DEFAULTS_MANIFEST=scratch)
        try:
            with discovery.open("w") as output:
                subprocess.run([*swift, "list", *flags], stdout=output, env=env, check=True, timeout=600)
            pattern = "^myCoderTests[.](" + "|".join(SUITES) + ")/"
            subprocess.run([*swift, *flags, "--no-parallel", "--filter", pattern,
                            "--xunit-output", report], env=env, check=True, timeout=600)
            subprocess.run([sys.executable, "-B", "-c", VERIFIER, discovery, report, *SUITES], check=True)
        finally:
            subprocess.run([sys.executable, "-B", "scripts/finish_test_defaults.py", scratch], check=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
