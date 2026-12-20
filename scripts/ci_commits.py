"""План проверок GitHub Actions для PR и каждого нового SHA в main.

Каждая строка матрицы — ревизия и база, с которой её сравнивает
diff-coverage (книга улучшений, п. 6.5):

* push в main — каждый новый коммит со своим первым родителем, поэтому
  отчёт есть у каждого SHA, а не только у вершины push;
* push, у которого прежней вершины нет в истории checkout (force-push
  стёр её из всех веток), — коммиты из списка события push
  (`github.event.commits`), каждый со своим родителем;
* создание ветки (before = нули) — только вершина с её родителем: вся
  ранее существовавшая история в матрицу не разворачивается;
* pull_request — синтетический merge-коммит GitHub против его первого
  родителя (вершины базовой ветки, с которой GitHub слил PR). Так в
  отчёт не попадают коммиты базовой ветки, если `pull_request.base.sha`
  события устарел.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

# SHA-1 пустого дерева Git для первого коммита репозитория.
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
ZERO_SHA = "0" * 40
MAX_ROWS = 256


def is_sha(value):
    """- Input: строка. - Output: True для полного SHA-1 в нижнем регистре."""
    return bool(re.fullmatch(r"[0-9a-f]{40}", value or ""))


def matrix(root, event, head, base, pushed=None):
    """Возвращает ревизии и их базы для сравнения по истории полного checkout.

    - Input: `root` — корень checkout; `event` — push или pull_request;
      `head` — github.sha; `base` — before для push, base.sha для PR;
      `pushed` — SHA из события push (используются, только если `base`
      нет в локальной истории).
    - Output: {"include": [{"sha", "base", "coverage"}, ...]}.
    - What: строит пары «ревизия — база» по правилам из описания модуля.
    """
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, text=True,
                                       stderr=subprocess.DEVNULL).strip()

    def known_commit(sha):
        try:
            git("cat-file", "-e", f"{sha}^{{commit}}")
        except subprocess.CalledProcessError:
            return False
        return True

    def with_parent(sha):
        line = git("rev-list", "--parents", "-n", "1", sha)
        _, *parents = line.split()
        return sha, parents[0] if parents else EMPTY_TREE

    if event not in ("push", "pull_request") or not all(is_sha(sha) for sha in (head, base)):
        raise ValueError("Для CI нужны push или pull_request и полные SHA")
    if not known_commit(head):
        raise ValueError(f"Ревизии {head} нет в checkout")

    if event == "pull_request":
        # github.sha у PR — синтетическое слияние; его первый родитель —
        # ровно та вершина базовой ветки, с которой GitHub слил PR.
        _, *parents = git("rev-list", "--parents", "-n", "1", head).split()
        pairs = [(head, parents[0] if len(parents) > 1 else base)]
    elif base == ZERO_SHA:
        # Создание ветки: предыдущей вершины нет, проверяем только вершину.
        pairs = [with_parent(head)]
    elif known_commit(base):
        revisions = git(
            "rev-list", "--parents", "--reverse", "--topo-order", f"{base}..{head}"
        ).splitlines()
        pairs = []
        for revision in revisions:
            sha, *parents = revision.split()
            pairs.append((sha, parents[0] if parents else EMPTY_TREE))
        if not pairs:  # откат ветки на уже существующий SHA
            pairs = [with_parent(head)]
    else:
        # Force-push: прежней вершины нет ни в одной ветке checkout. Берём
        # список коммитов самого события; без него — хотя бы вершину.
        listed = [sha for sha in (pushed or []) if is_sha(sha) and known_commit(sha)]
        pairs = [with_parent(sha) for sha in listed] or [with_parent(head)]
        if pairs[-1][0] != head:
            pairs.append(with_parent(head))
        print(f"::warning::Прежней вершины {base} нет в истории: "
              f"план по списку события push ({len(pairs)} SHA)", file=sys.stderr)

    if len(pairs) > MAX_ROWS:
        raise ValueError("В push больше 256 коммитов. Матрица Actions не может проверить все SHA.")

    rows = []
    for sha, parent in pairs:
        swift = git("diff", "--name-only", parent, sha, "--", "*.swift")
        rows.append(dict(sha=sha, base=parent, coverage=bool(swift)))
    return {"include": rows}


def pushed_from_env(raw):
    """- Input: JSON-массив SHA из `toJSON(github.event.commits.*.id)` или пусто.
    - Output: список строк (пустой для PR, null и мусора)."""
    try:
        value = json.loads(raw) if raw else []
    except json.JSONDecodeError:
        return []
    return [item for item in value if isinstance(item, str)] if isinstance(value, list) else []


if __name__ == "__main__":
    plan = matrix(Path.cwd(), os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_SHA"],
                  os.environ["BASE_SHA"], pushed_from_env(os.environ.get("PUSHED_SHAS", "")))
    print("matrix=" + json.dumps(plan, separators=(",", ":")))
