#!/usr/bin/env python3
"""Emit added physical line numbers in production Swift for the lint gate."""
import argparse
import json
from pathlib import Path
import re
import subprocess

from diff_coverage import changed_lines


def changed_production_lines(root, base):
    if not re.fullmatch(r"[0-9a-f]{40}", base):
        raise ValueError("Expected the immutable CI base SHA")
    patch = subprocess.check_output([
        "git", "-c", "core.quotePath=false", "diff", "--unified=0",
        "--inter-hunk-context=0", "--text", "--no-textconv", "--no-ext-diff",
        "--no-color", "--find-renames", "--src-prefix=a/", "--dst-prefix=b/",
        base, "HEAD", "--", ":(top,glob)myCoder/Sources/**/*.swift",
    ], cwd=root).decode("utf-8", errors="surrogateescape")
    return {path: sorted(lines) for path, lines in changed_lines(patch).items()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    args = parser.parse_args()
    try:
        print(json.dumps(changed_production_lines(Path.cwd(), args.base), sort_keys=True))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot determine added Swift lines: {error}\n")
