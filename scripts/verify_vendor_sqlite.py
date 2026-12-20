"""Verify the vendored SQLite.swift sources and MIT notice against upstream Git."""

import hashlib
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1] / "vendor" / "SQLite.swift" / "Sources" / "SQLite"
SOURCE_TREE = "90f423bc0e1b97c30149aa54192a2a1f15506aca"
LICENSE_BLOB = "13303c1135db7e9589fd1b66edffbb5a4fb6f2bc"


def object_id(kind, payload):
    header = f"{kind} {len(payload)}\0".encode("ascii")
    return hashlib.sha1(header + payload).digest()


def tree_id(root):
    entries = []
    for child in root.iterdir():
        if root == ROOT and child.name == "LICENSE.txt":
            continue
        name = child.name.encode("utf-8")
        if child.is_symlink():
            raise ValueError(f"unexpected symlink: {child}")
        if child.is_dir():
            entries.append((name + b"/", b"40000 " + name, tree_id(child)))
        elif child.is_file():
            mode = b"100755" if child.stat().st_mode & 0o111 else b"100644"
            entries.append((name, mode + b" " + name, object_id("blob", child.read_bytes())))
        else:
            raise ValueError(f"unexpected source entry: {child}")
    return object_id("tree", b"".join(entry + b"\0" + digest for _, entry, digest in sorted(entries)))


def main():
    license_file = ROOT / "LICENSE.txt"
    try:
        if license_file.is_symlink() or object_id("blob", license_file.read_bytes()).hex() != LICENSE_BLOB:
            raise ValueError("MIT license differs from the pinned upstream")
        if tree_id(ROOT).hex() != SOURCE_TREE:
            raise ValueError("SQLite.swift source tree differs from the pinned upstream")
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1
    print("SQLite.swift 0.16.0: upstream sources and MIT license verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
