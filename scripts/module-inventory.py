#!/usr/bin/env python3
"""Классификация файлов Sources по импортам для модулизации.

Печатает бакеты: Foundation-only / SQLite / UI-AppKit по папкам.
Foundation-only в одном модуле ещё не значит «чистый»: файл может
ссылаться на типы UI (Color.mimo, AppState), поэтому список —
только верхняя граница кандидатов в Core.
"""

import collections
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else "myCoder/Sources"
HEAVY = {"SwiftUI", "AppKit", "Quartz", "QuartzCore", "WebKit",
         "UniformTypeIdentifiers"}

buckets = collections.Counter()
by_folder = {}
total = 0
for dirpath, _, files in os.walk(ROOT):
    for name in files:
        if not name.endswith(".swift"):
            continue
        total += 1
        path = os.path.join(dirpath, name)
        src = open(path, encoding="utf-8", errors="ignore").read()
        imports = set(re.findall(r"^import\s+(\w+)", src, re.M))
        top = os.path.relpath(path, ROOT).split(os.sep)[0]
        if imports & HEAVY:
            bucket = "UI/AppKit"
        elif "SQLite" in imports:
            bucket = "SQLite"
        else:
            bucket = "Foundation-only"
        buckets[bucket] += 1
        by_folder.setdefault(top, collections.Counter())[bucket] += 1

print(f"total swift: {total}")
print(dict(buckets))
for top in sorted(by_folder):
    print(top, dict(by_folder[top]))
