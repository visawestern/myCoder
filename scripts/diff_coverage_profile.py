#!/usr/bin/env python3
"""Fingerprint a complete diff-coverage run's local SwiftPM artifacts."""

import hashlib
import json
import os
from pathlib import Path
import stat
import sys


def identity(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def artifact(path):
    path = path.resolve(strict=True)
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        before = os.fstat(stream.fileno())
        if not stat.S_ISREG(before.st_mode):
            raise ValueError(f"не обычный файл: {path}")
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        if identity(before) != identity(path.stat()):
            raise ValueError(f"файл изменился при чтении: {path}")
    return [str(path), digest.hexdigest()]


def receipt(root, target, profile, binary):
    return {
        # v1 allowed a pruned graph; v2 did not check ignored Swift sources.
        # Neither can attest a new report when reused, even if the ignored
        # source has since been removed and the old profile/binary still match.
        "version": 3,
        "swiftpm_graph": "unscoped",
        "checkout": str(root.resolve(strict=True)),
        "commit": target,
        "profile": artifact(profile),
        "binary": artifact(binary),
    }


def main(argv):
    try:
        if len(argv) == 2 and argv[0] == "identity":
            try:
                print(json.dumps(identity(Path(argv[1]).stat())))
            except FileNotFoundError:
                print("missing")
        elif len(argv) == 5 and argv[0] == "receipt":
            _, root, target, profile, binary = argv
            print(json.dumps(receipt(Path(root), target, Path(profile), Path(binary)), sort_keys=True))
        else:
            raise ValueError("неверные параметры сверки профиля")
    except (OSError, ValueError) as error:
        print(f"diff-coverage: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
