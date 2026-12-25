"""Select local Swift test modules and record successful, unfiltered inputs."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

# Production modules have their own focused suites. SwiftPM still builds the
# complete dependency graph of each suite. Test helpers have multiple owners.
SUITES = {
    "MyCoderCoreTests": ("CoreTests", "Sources/Core", "TestSupport/Common"),
    "MyCoderStorageTests": ("StorageTests", "Sources/Storage", "TestSupport/Common", "TestSupport/Storage"),
    "MyCoderServicesExecutionTests": ("ServicesExecutionTests", "Sources/ServicesExecution", "TestSupport/Common"),
    "MyCoderServicesLoggingTests": ("ServicesLoggingTests", "Sources/ServicesLogging", "TestSupport/Common"),
    "MyCoderPassiveServicesTests": ("PassiveServicesTests", "Sources/ServicesLayer", "TestSupport/Common"),
    "MyCoderServicesTests": ("ServicesTests", "Sources/ServicesLayer", "TestSupport/Common", "TestSupport/Storage"),
    "MyCoderLintTests": ("LintTests", "Lint"),
    "MyCoderPassiveUITests": ("PassiveUITests", "Sources/UILayer"),
    "myCoderTests": ("Tests", "Sources/AppEntry", "Sources/UILayer", "Resources", "TestSupport/Common", "TestSupport/Storage"),
}
SHARED = {"Package.swift", "Package.resolved"}
VENDORED_SQLITE = "vendor/SQLite.swift/"
STATE = Path(".build/test-module-inputs-v1.json")


def git(*args):
    return subprocess.check_output(["git", *args])


def paths(*args):
    return {os.fsdecode(p) for p in git(*args).split(b"\0") if p}


def owners(path):
    if path in SHARED:
        return set(SUITES)
    if path.startswith(VENDORED_SQLITE):
        return set(SUITES) - {"MyCoderCoreTests", "MyCoderLintTests"}
    selected = {test for test, dirs in SUITES.items() if any(path.startswith(f"myCoder/{d}/") for d in dirs)}
    # The passive service feed/scroll tests also read the exact UI source
    # contracts via RepoRoot.chatPanelSourceText and sourceText. Follow those
    # files without adding an unnecessary UI module build dependency.
    ui = Path(path)
    views = Path("myCoder/Sources/UILayer/Views")
    chat_panel = ui.parent == views and ui.name.startswith("ChatPanelView") and ui.suffix == ".swift"
    scroll_signals = ui == views / "Components" / "ChatScrollSystemSignals.swift"
    if chat_panel or scroll_signals:
        selected.add("MyCoderPassiveServicesTests")
    return selected


def changed(base):
    # --no-renames retains both affected modules for a cross-directory move.
    dirty = paths("ls-files", "-z", "--others", "--exclude-standard")
    if base is None:
        dirty |= paths("diff", "--no-renames", "--name-only", "-z", "HEAD", "--")
        if dirty:
            return dirty
        head = git("rev-list", "--parents", "-n", "1", "HEAD").split()
        if len(head) < 2:
            return set()
        base = head[1].decode()
    rev = git("rev-parse", "--verify", "--end-of-options", base + "^{commit}").strip().decode()
    return dirty | paths("diff", "--no-renames", "--name-only", "-z", rev, "--")


def snapshot():
    # Hash the actual worktree, so committing an already tested edit is free.
    # A deletion, branch switch or revert still changes the owning suite.
    hashes = {s: hashlib.sha256() for s in SUITES}
    files = paths("ls-files", "-z", "--cached", "--others", "--exclude-standard", "--",
                  "myCoder", VENDORED_SQLITE, *sorted(SHARED))
    for path in sorted(files):
        modules = owners(path)
        if not modules or not os.path.isfile(path):
            continue
        record = os.fsencode(path) + b"\0" + hashlib.sha256(Path(path).read_bytes()).digest()
        for name in modules:
            hashes[name].update(record)
    return {name: digest.hexdigest() for name, digest in hashes.items()}


def save(state):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=STATE.parent, delete=False) as f:
        json.dump(state, f, sort_keys=True)
    os.replace(f.name, STATE)


def select(since):
    if since is not None or not STATE.exists():
        selected = {name for path in changed(since) for name in owners(path)}
        if since is not None:
            return selected, None, None
        current = snapshot()
        previous = {name: value for name, value in current.items() if name not in selected}
    else:
        previous = json.loads(STATE.read_text())
        current = snapshot()
        selected = {name for name, value in current.items() if previous.get(name) != value}
    return selected, previous, current


def filter_targets(args):
    # Exact suite names typically match the filename. Let SwiftPM search all
    # automatic suites for arbitrary regexes and names with no matching file.
    names = [arg.split("=", 1)[1] for arg in args if arg.startswith("--filter=")]
    names += [args[i+1] for i, arg in enumerate(args) if arg == "--filter" and i+1 < len(args)]
    result = set()
    for branch in (part for value in names for part in value.split("|")):
        match = re.fullmatch(r"([a-zA-Z0-9_]+)(?:/[a-zA-Z0-9_]+)?", branch)
        if not match:
            return None
        name = match.group(1)
        found = {test for test, dirs in SUITES.items()
                 if (Path("myCoder") / dirs[0] / (name + ".swift")).is_file()}
        if not found:
            return None
        result.update(found)
    return result or None


def main():
    options = argparse.ArgumentParser(allow_abbrev=False)
    options.add_argument("--since", metavar="REV")
    options.add_argument("--plan", action="store_true", help="show the selected modules without running tests")
    opts, flags = options.parse_known_args()
    if opts.since is None and any(a == "--filter" or a.startswith("--filter=") for a in flags):
        modules = filter_targets(flags)
        if not modules:
            if opts.plan:
                print("Search all automatic test targets")
                return
            subprocess.run(["./scripts/run-tests-only.sh", "--all", *flags], check=True)
            return
        previous = None
    else:
        modules, previous, current = select(opts.since)
    if not modules:
        print("No changed automatic test modules.")
    # Never promote a partial/filtered run to a complete module check.
    record = previous is not None and not opts.plan and not flags
    if record and not STATE.exists():
        save(previous)
    for module in SUITES:
        if module not in modules:
            continue
        print(module, flush=True)
        if not opts.plan:
            subprocess.run(["./scripts/test-module.sh", module, "--jobs", "8", *flags], check=True)
            if record:
                previous[module] = current[module]
                save(previous)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode)
    except (OSError, ValueError) as exc:
        sys.exit(f"Could not select test modules: {exc}")
