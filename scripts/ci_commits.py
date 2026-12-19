"""План проверок GitHub Actions для PR и каждого нового SHA в main."""

import json
import os
import re
import subprocess
from pathlib import Path

# SHA-1 пустого дерева Git для первого коммита репозитория.
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"


def matrix(root, event, head, base):
    """Возвращает ревизии и их базы для сравнения по истории полного checkout."""
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

    if event not in ("push", "pull_request") or not all(
        re.fullmatch(r"[0-9a-f]{40}", sha) for sha in (head, base)
    ):
        raise ValueError("Для CI нужны push или pull_request и полные SHA")

    if event == "pull_request":
        # github.sha у PR — синтетическое слияние с точной базой события.
        pairs = [(head, base)]
    else:
        # У создания ветки нет предыдущей вершины. Не разворачиваем всю
        # ранее существовавшую историю в матрицу новой ветки.
        revisions = [] if base == "0" * 40 else git(
            "rev-list", "--parents", "--reverse", "--topo-order", f"{base}..{head}"
        ).splitlines()
        if not revisions:  # первая публикация или откат на существующий SHA
            revisions = [git("rev-list", "--parents", "-n", "1", head)]
        if len(revisions) > 256:
            raise ValueError("В push больше 256 коммитов. Матрица Actions не может проверить все SHA.")
        pairs = []
        for revision in revisions:
            sha, *parents = revision.split()
            parent = parents[0] if parents else EMPTY_TREE
            pairs.append((sha, parent))

    rows = []
    for sha, parent in pairs:
        swift = git("diff", "--name-only", parent, sha, "--", "*.swift")
        rows.append(dict(sha=sha, base=parent, coverage=bool(swift)))
    return {"include": rows}


if __name__ == "__main__":
    plan = matrix(Path.cwd(), os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_SHA"],
                  os.environ["BASE_SHA"])
    print("matrix=" + json.dumps(plan, separators=(",", ":")))
