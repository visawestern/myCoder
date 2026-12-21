#!/usr/bin/env python3
"""Verify the linter's opt-in against executed Swift frontend commands."""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent


def run_swift(arguments, environment):
    process = subprocess.run(
        ["swift", *arguments], cwd=ROOT, env=environment, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300,
    )
    if process.returncode:
        command = shlex.join(process.args)
        tail = "\n".join(process.stdout.splitlines()[-45:])
        raise RuntimeError(f"{command} (exit {process.returncode})\n{tail}")
    return process.stdout


def assert_language(output, target, expected):
    modes = []
    for line in output.splitlines():
        if "swift-frontend" not in line or " -module-name " not in line:
            continue
        try:
            command = shlex.split(line)
        except ValueError:
            continue
        if len(command) < 2 or Path(command[0]).name != "swift-frontend" or command[1] != "-frontend":
            continue
        module = [value for flag, value in zip(command, command[1:]) if flag == "-module-name"]
        if module != [target]:
            continue
        versions = [value for flag, value in zip(command, command[1:]) if flag == "-swift-version"]
        modes.append(versions[-1] if versions else None)
    if not modes or any(mode != expected for mode in modes):
        raise RuntimeError(f"{target}: expected Swift {expected}, observed frontend modes {modes}")
    print(f"{target}: Swift {expected} in {len(modes)} frontend commands")


def main():
    environment = os.environ.copy()
    for key in ("MYCODER_SCOPED_TEST_TARGET", "MYCODER_INCREMENTAL_RELEASE"):
        environment.pop(key, None)
    try:
        version = run_swift(["--version"], environment)
        major = re.search(r"Swift version ([0-9]+)", version)
        if not major or int(major.group(1)) < 6:
            raise RuntimeError("The linter opt-in requires a Swift 6 or newer toolchain to verify.")
        with tempfile.TemporaryDirectory(prefix="mycoder-lint-mode-") as directory:
            normal = str(Path(directory) / "normal")
            scoped = str(Path(directory) / "scoped")
            # Deliberately do not pass any language flags. This must exercise
            # the same per-target settings that a normal build would use.
            flags = ["--jobs", "4", "-Xswiftc", "-warnings-as-errors", "-v"]
            for target, expected in (("MyCoderLint", "6"), ("MyCoderTestSupport", "5")):
                output = run_swift(["build", "--target", target, "--scratch-path", normal, *flags], environment)
                assert_language(output, target, expected)
            environment["MYCODER_SCOPED_TEST_TARGET"] = "MyCoderLintTests"
            output = run_swift(["test", "--scratch-path", scoped, *flags], environment)
            assert_language(output, "MyCoderLint", "6")
            assert_language(output, "MyCoderLintTests", "6")
            for line in output.splitlines():
                if "Test run with " in line:
                    print(line)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
