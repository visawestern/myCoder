"""Run C01-07 examples outside the checkout. See README.md for prerequisites."""

import argparse
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
from datetime import UTC, datetime
from pathlib import Path

SOURCE = Path(__file__).resolve().parent


def run(folder, *args):
    result = subprocess.run(args, cwd=folder, text=True, stdout=subprocess.PIPE, check=False)
    if result.returncode:
        print(result.stdout, file=sys.stderr)
        result.check_returncode()
    return result.stdout.strip()


def record(language, environment, scope, result):
    host = "macOS " + platform.mac_ver()[0] if platform.system() == "Darwin" else platform.system()
    return {
        "id": f"manual-{language}-architecture-planning",
        "version": "1.0",
        "environment": f"{host} {platform.machine()}, {environment}",
        "scope": scope,
        "result": result,
        "dateUTC": datetime.now(UTC).date().isoformat(),
    }


def rust(folder):
    run(folder, "cargo", "generate-lockfile", "--offline")
    for crate, count, target in [
        ("core", 2, ["--lib"]),
        ("storage", 2, ["--lib"]),
        ("cli", 4, ["--test", "process"]),
    ]:
        log = run(
            folder, "cargo", "test", "--offline", "--locked", "-p", crate, *target, "--", "--test-threads=1"
        )
        print(log)
        if f"test result: ok. {count} passed; 0 failed; 0 ignored" not in log:
            raise RuntimeError(f"Unexpected Rust test count for {crate}")
    versions = [run(folder, tool, "--version").split(" (")[0] for tool in ("rustc", "cargo")]
    return record(
        "rust",
        ", ".join(versions + ["edition 2024"]),
        "Локальные пакеты core, storage и cli. Отказ через Write, отмена до первой записи. "
        "Параллелизм и производительность не измерялись.",
        "8/8 тестов. core разобрал card:42. storage вернул PermissionDenied после одной попытки. "
        "Отмена и пропуск вызвали 0 записей. Процесс cli вывел saved 42 с кодом 0, пропустил "
        "note:42, вернул 2 для card:0 и 3 при отмене. Проверены stdout и stderr.",
    )


def react(folder, fetch):
    run(
        folder,
        "npm",
        "install",
        "--ignore-scripts",
        "--no-package-lock",
        "--no-audit",
        "--no-fund",
        "--logs-max=0",
        "--prefer-offline" if fetch else "--offline",
    )
    subprocess.run(["./node_modules/.bin/tsc", "-p", "tsconfig.json"], cwd=folder, check=True)
    log = run(folder, "node", "--test", "--test-reporter=tap", "list.test.cjs")
    print(log)
    if not {"# tests 2", "# pass 2", "# fail 0", "# skipped 0"} <= set(log.splitlines()):
        raise RuntimeError("Unexpected React test count")
    versions = run(
        folder,
        "node",
        "-p",
        """
        ["Node.js " + process.version, ...["react","react-dom","typescript","jsdom"]
        .map(n => n + " " + require(n+"/package.json").version)].join(", ")""",
    )
    return record(
        "react",
        versions,
        "TypeScript strict, локальные ответы, чистая функция и компонент в jsdom. "
        "Скорость и отрисовка в браузере не измерялись.",
        "2/2 тестов. В DOM сначала «Загрузка», затем «Север» и «Юг». При отказе повторного "
        "запроса отображалась «Ошибка загрузки» без карточек. Пустой ответ дал «Нет карточек». "
        "Запоздалый ответ не вернул прежний список.",
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", choices=["all", "code", "media"], nargs="?", default="all")
    parser.add_argument("--fetch-npm", action="store_true", help="Allow fetching missing npm packages")
    args = parser.parse_args()
    scratch = Path(tempfile.mkdtemp(prefix="c01-examples-")).resolve()
    print(f"Output directory: {scratch}", flush=True)
    os.environ.update(
        TMPDIR=str(scratch),
        CARGO_NET_OFFLINE="true",
        RUSTUP_NO_UPDATE_CHECK="1",
        npm_config_update_notifier="false",
        NO_COLOR="1",
    )
    rows = []
    if args.group in ("all", "code"):
        for folder in ("rust", "react"):
            shutil.copytree(
                SOURCE / folder,
                scratch / folder,
                ignore=shutil.ignore_patterns(
                    "node_modules", "dist", "target", "*.lock", "package-lock.json"
                ),
            )
        rows.append(rust(scratch / "rust"))
        rows.append(react(scratch / "react", args.fetch_npm))
    if args.group in ("all", "media"):
        folder = scratch / "media"
        folder.mkdir()
        subprocess.run([sys.executable, str(SOURCE / "check_media.py")], cwd=folder, check=True)
        rows.extend(json.loads((folder / "results.json").read_text()))
    report = scratch / "results.json"
    report.write_text(json.dumps(rows, ensure_ascii=False, indent=2) + "\n")
    print(f"{len(rows)} examples passed. Results: {report}")


if __name__ == "__main__":
    main()
