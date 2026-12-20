"""Identify the contents of the app or its inputs independently of mtimes."""
import hashlib
import os
from pathlib import Path
import sys


def bundle_digest(identity, paths):
    digest = hashlib.sha256(identity.encode() + b"\0")
    for root in paths:
        files = [root, *sorted(root.rglob("*"))] if root.is_dir() else [root]
        for file in files:
            digest.update(os.fsencode(file.relative_to(root.parent)) + b"\0")
            digest.update(str(file.lstat().st_mode).encode() + b"\0")
            if file.is_symlink():
                digest.update(os.fsencode(os.readlink(file)) + b"\0")
            elif file.is_file():
                content = hashlib.sha256()
                with file.open("rb") as stream:
                    for block in iter(lambda: stream.read(1024 * 1024), b""):
                        content.update(block)
                digest.update(content.digest())
    return digest.hexdigest()


if __name__ == "__main__":
    print(bundle_digest(sys.argv[1], map(Path, sys.argv[2:])))
