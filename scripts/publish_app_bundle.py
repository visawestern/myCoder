"""Publish a fully prepared bundle, release plist and packaging receipt."""
import os
from pathlib import Path
import shutil
import signal
import sys
import tempfile


def _prepare_file(source, target, scratch, prepared):
    # Stage each file on its destination filesystem (including a separate
    # SwiftPM scratch volume). Preparing these copies cannot touch live files.
    directory = Path(tempfile.mkdtemp(prefix=".mycoder-publish.", dir=target.parent))
    scratch.append(directory)
    pending, previous = directory / "next", directory / "previous"
    shutil.copy2(source, pending)
    if os.path.lexists(target):
        shutil.copy2(target, previous, follow_symlinks=False)
    prepared.append((pending, target, previous))


def publish_app(staged, target, stamp, stamp_target, version=None, *, on_commit=None):
    previous_app = staged.parent / "previous.app"
    scratch, prepared, preserve = [], [], set()
    try:
        if version is not None:
            _prepare_file(*version, scratch, prepared)
        _prepare_file(stamp, stamp_target, scratch, prepared)

        # The caller assembles and verifies the complete new app first. Keep
        # the old directory available for rollback until all renames succeed.
        if os.path.lexists(target):
            os.replace(target, previous_app)
        os.replace(staged, target)
        for pending, destination, _ in prepared:
            os.replace(pending, destination)
        if on_commit is not None:
            on_commit()
    except BaseException:
        for pending, destination, previous in reversed(prepared):
            if pending.exists():  # This file was never installed.
                continue
            try:
                if os.path.lexists(previous):
                    os.replace(previous, destination)
                else:
                    destination.unlink()
            except OSError as error:
                preserve.add(pending.parent)
                print(f"Could not restore {destination}: {error}; recovery: {pending.parent}",
                      file=sys.stderr)
        try:
            if not staged.exists():
                os.replace(target, staged)
            if os.path.lexists(previous_app):
                os.replace(previous_app, target)
        except OSError as error:
            # The caller leaves the staging directory in place if it holds
            # the previous app and also prints its path.
            print(f"Could not restore {target}: {error}", file=sys.stderr)
        raise
    finally:
        for directory in scratch:
            if directory not in preserve:
                shutil.rmtree(directory, ignore_errors=True)


def _interrupted(signum, _frame):
    # Let rollback finish even if another cancellation arrives.
    signal.signal(signum, signal.SIG_IGN)
    raise InterruptedError(f"publication interrupted by signal {signum}")


def _committed():
    # All names are installed. Cancellation during private cleanup is too late.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, _interrupted)
    staged, target, stamp, stamp_target, *version = map(Path, sys.argv[1:])
    try:
        publish_app(staged, target, stamp, stamp_target, version or None, on_commit=_committed)
    except (OSError, KeyboardInterrupt) as error:
        sys.exit(f"Could not publish the prepared app: {error}")
