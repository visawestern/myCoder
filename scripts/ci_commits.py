"""План проверок GitHub Actions для PR и каждого нового SHA в main.

Каждая строка матрицы — ревизия и база, с которой её сравнивает
diff-coverage (книга улучшений, п. 6.5):

* push в main — каждый новый коммит со своим первым родителем, поэтому
  отчёт есть у каждого SHA, а не только у вершины push;
* push, у которого прежней вершины нет в истории checkout (force-push
  стёр её из всех веток), — проверенный список коммитов события push
  (`github.event.commits`), каждый со своим родителем. Пустой, повреждённый
  или явно неполный список останавливает планирование; без прежней вершины
  нельзя подтвердить начало нового отрезка истории;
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
    return isinstance(value, str) and bool(re.fullmatch(r"[0-9a-f]{40}", value))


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
            return git("cat-file", "-t", sha) == "commit"
        except subprocess.CalledProcessError:
            return False

    def with_parent(sha):
        line = git("rev-list", "--parents", "-n", "1", sha)
        _, *parents = line.split()
        return sha, parents[0] if parents else EMPTY_TREE

    if event not in ("push", "pull_request") or not all(is_sha(sha) for sha in (head, base)):
        raise ValueError("Для CI нужны push или pull_request и полные SHA")
    # Both endpoint objects can exist in a shallow clone even when Git
    # suppresses an intermediate commit or treats a boundary as a root.
    if git("rev-parse", "--is-shallow-repository") != "false":
        raise ValueError("Для плана CI нужна полная история Git (fetch-depth: 0)")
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
        # Without the previous tip there is no graph-based recovery. Do not
        # turn a malformed or unverifiable announcement into a green tip-only run.
        if not pushed or not all(is_sha(sha) for sha in pushed):
            raise ValueError(f"Нет прежней вершины {base} и полного списка SHA события push")
        if head not in pushed or len(set(pushed)) != len(pushed):
            raise ValueError(f"Список SHA события push должен содержать вершину {head} и не иметь повторов")
        if len(pushed) > MAX_ROWS:
            raise ValueError("В push больше 256 коммитов. Матрица Actions не может проверить все SHA.")
        for sha in pushed:
            if not known_commit(sha):
                raise ValueError(f"Заявленной ревизии {sha} нет в checkout")
            try:
                git("merge-base", "--is-ancestor", sha, head)
            except subprocess.CalledProcessError as error:
                raise ValueError(f"Заявленная ревизия {sha} недостижима из вершины {head}") from error
        # Every descendant of an announced-new commit on a path to head
        # is new too: an old tip that reached it would also reach the
        # announced commit. Exclude old or independent ancestry for which
        # the missing former tip gives us no evidence either way.
        announced = set(pushed)
        for sha in pushed:
            if sha == head:
                continue
            path = git("rev-list", "--ancestry-path", f"{sha}..{head}").splitlines()
            missing = next((revision for revision in path if revision not in announced), None)
            if missing:
                raise ValueError(
                    f"Список SHA события push пропустил {missing} на пути от {sha} до {head}"
                )
        pairs = [with_parent(sha) for sha in pushed]
        print(f"::warning::Прежней вершины {base} нет в истории: "
              f"план по списку события push ({len(pairs)} SHA)", file=sys.stderr)

    if len(pairs) > MAX_ROWS:
        raise ValueError("В push больше 256 коммитов. Матрица Actions не может проверить все SHA.")

    rows = []
    for sha, parent in pairs:
        swift = git("diff", "--no-renames", "--name-only", parent, sha, "--", "*.swift")
        rows.append(dict(sha=sha, base=parent, coverage=bool(swift)))
    return {"include": rows}


def pushed_from_env(raw):
    """- Input: JSON-массив SHA из `toJSON(github.event.commits.*.id)` или пусто.
    - Output: список строк (пустой для PR, null и мусора)."""
    try:
        value = json.loads(raw) if raw else []
    except json.JSONDecodeError:
        return []
    return value if isinstance(value, list) and all(is_sha(item) for item in value) else []


if __name__ == "__main__":
    plan = matrix(Path.cwd(), os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_SHA"],
                  os.environ["BASE_SHA"], pushed_from_env(os.environ.get("PUSHED_SHAS", "")))
    print("matrix=" + json.dumps(plan, separators=(",", ":")))
