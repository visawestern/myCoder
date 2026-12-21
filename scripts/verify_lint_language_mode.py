#!/usr/bin/env python3
"""Verify staged Swift 6 opt-ins and the unchanged package Swift 5 default."""
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent


def run_swift(arguments, environment, cwd=ROOT):
    process = subprocess.run(
        ["swift", *arguments], cwd=cwd, env=environment, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300,
    )
    if process.returncode:
        command = shlex.join(process.args)
        tail = "\n".join(process.stdout.splitlines()[-45:])
        raise RuntimeError(f"{command} (exit {process.returncode})\n{tail}")
    return process.stdout


def assert_language(output, target, expected, label=None):
    description = f"{target} ({label})" if label else target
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
        raise RuntimeError(f"{description}: expected Swift {expected}, observed frontend modes {modes}")
    print(f"{description}: Swift {expected} in {len(modes)} frontend commands")


def default_control_checkout(directory):
    """Build the same portable sources without a target override in the same manifest."""
    checkout = Path(directory) / "control-checkout"
    source = Path("myCoder/TestSupport/Common")
    shutil.copytree(ROOT / source, checkout / source)
    # Keep the real manifest's tools version and package-wide language settings.
    # Discard the other targets only so this control needs no SDK or SQLite.
    control_manifest = (ROOT / "Package.swift").read_text(encoding="utf-8")
    control_manifest += """

guard let languageControl = package.targets.first(where: { $0.name == "MyCoderTestSupport" }),
      languageControl.dependencies.isEmpty else {
    fatalError("The Swift language control must be a dependency-free real target.")
}
languageControl.swiftSettings = []
package.targets = [languageControl]
package.products = []
package.dependencies = []
"""
    (checkout / "Package.swift").write_text(control_manifest, encoding="utf-8")
    return checkout


def main():
    environment = os.environ.copy()
    for key in ("MYCODER_SCOPED_TEST_TARGET", "MYCODER_INCREMENTAL_RELEASE"):
        environment.pop(key, None)
    try:
        version = run_swift(["--version"], environment)
        major = re.search(r"Swift version ([0-9]+)", version)
        if not major or int(major.group(1)) < 6:
            raise RuntimeError("Swift language opt-ins require a Swift 6 or newer toolchain to verify.")
        with tempfile.TemporaryDirectory(prefix="mycoder-swift-mode-") as directory:
            normal = str(Path(directory) / "normal")
            scoped = str(Path(directory) / "scoped")
            # Deliberately do not pass any language flags. This must exercise
            # the same per-target settings that a normal build would use.
            flags = ["--jobs", "4", "-Xswiftc", "-warnings-as-errors", "-v"]
            for target in ("MyCoderLint", "MyCoderTestSupport"):
                output = run_swift(["build", "--target", target, "--scratch-path", normal, *flags], environment)
                assert_language(output, target, "6")
            control = default_control_checkout(directory)
            output = run_swift(
                ["build", "--target", "MyCoderTestSupport", "--scratch-path",
                 str(Path(directory) / "control-build"), *flags],
                environment, cwd=control,
            )
            assert_language(output, "MyCoderTestSupport", "5", label="package default control")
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
