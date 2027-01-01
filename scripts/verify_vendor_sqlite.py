"""Verify the pinned upstream SQLite.swift tree, one reviewed local delta and MIT notice offline."""

import hashlib
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1] / "vendor" / "SQLite.swift" / "Sources" / "SQLite"
UPSTREAM_SOURCE_TREE = "90f423bc0e1b97c30149aa54192a2a1f15506aca"
APPROVED_LOCAL_SOURCE_TREE = "984fbd0e978423506d4757b9bb6896574ffdef0b"
APPROVED_PATCH_COMMIT = "cceb52d6064e630fbe109e2a050fcb44369dc791"
PATCHED_SOURCE = Path("Core/Connection.swift")
UPSTREAM_CONNECTION_BLOB = "00ba064c388c62d73897ffcbccbc5234efc9db7b"
APPROVED_CONNECTION_BLOB = "faba89784baf774970cebf1e88283cfe4105d6c1"
LICENSE_BLOB = "13303c1135db7e9589fd1b66edffbb5a4fb6f2bc"


def object_id(kind, payload):
    header = f"{kind} {len(payload)}\0".encode("ascii")
    return hashlib.sha1(header + payload).digest()


def tree_id(root, *, reconstruct_upstream=False):
    entries = []
    for child in root.iterdir():
        if root == ROOT and child.name == "LICENSE.txt":
            continue
        name = child.name.encode("utf-8")
        if child.is_symlink():
            raise ValueError(f"unexpected symlink: {child}")
        if child.is_dir():
            entries.append((name + b"/", b"40000 " + name, tree_id(child, reconstruct_upstream=reconstruct_upstream)))
        elif child.is_file():
            mode = b"100755" if child.stat().st_mode & 0o111 else b"100644"
            digest = object_id("blob", child.read_bytes())
            if reconstruct_upstream and child.relative_to(ROOT) == PATCHED_SOURCE:
                if digest.hex() != APPROVED_CONNECTION_BLOB or mode != b"100644":
                    raise ValueError("SQLite.swift reviewed local savepoint patch differs")
                # Exactly this approved byte change is substituted for the
                # original upstream blob. Every other file remains physical.
                digest = bytes.fromhex(UPSTREAM_CONNECTION_BLOB)
            entries.append((name, mode + b" " + name, digest))
        else:
            raise ValueError(f"unexpected source entry: {child}")
    return object_id("tree", b"".join(entry + b"\0" + digest for _, entry, digest in sorted(entries)))


def main():
    license_file = ROOT / "LICENSE.txt"
    try:
        if license_file.is_symlink() or object_id("blob", license_file.read_bytes()).hex() != LICENSE_BLOB:
            raise ValueError("MIT license differs from the pinned upstream")
        if tree_id(ROOT, reconstruct_upstream=True).hex() != UPSTREAM_SOURCE_TREE:
            raise ValueError("SQLite.swift reconstructed upstream tree differs outside the reviewed local patch")
        if tree_id(ROOT).hex() != APPROVED_LOCAL_SOURCE_TREE:
            raise ValueError("SQLite.swift local source tree differs from the exact approved tree")
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1
    print(f"SQLite.swift 0.16.0: upstream tree, reviewed local savepoint patch {APPROVED_PATCH_COMMIT[:8]} and MIT license verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
