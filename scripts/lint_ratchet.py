#!/usr/bin/env python3
"""Ратчет долга линтера (книга улучшений, п. 9.3).

Baseline только запрещает рост. Этот отчёт показывает, сколько долга осталось,
какая недельная квота и к какому сроку цель будет достигнута.

Использование:
  python3 scripts/lint_ratchet.py            # отчёт
  python3 scripts/lint_ratchet.py --update   # записать текущие числа в state
  python3 scripts/lint_ratchet.py --check    # упасть, если долг вырос (CI)
"""
import json
import sys
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = ROOT / "scripts" / "lint-baseline.json"
STATE = ROOT / "docs" / "lint-ratchet-state.json"
WEEKLY_QUOTA = 200
TARGET_FUNCTION_CONTRACT = 1000


def totals():
    rules = json.loads(BASELINE.read_text())["rules"]
    return {rule: sum(entries.values()) for rule, entries in rules.items()}


def load_state():
    if STATE.exists():
        return json.loads(STATE.read_text())
    return {"recordedAt": None, "totals": {}, "weeklyQuota": WEEKLY_QUOTA,
            "targetFunctionContract": TARGET_FUNCTION_CONTRACT}


def save_state(current):
    today = date.today()
    contract = current.get("function-contract", 0)
    weeks = max(0, -(-(contract - TARGET_FUNCTION_CONTRACT) // WEEKLY_QUOTA))
    state = {
        "recordedAt": today.isoformat(),
        "totals": current,
        "weeklyQuota": WEEKLY_QUOTA,
        "targetFunctionContract": TARGET_FUNCTION_CONTRACT,
        "projectedTargetDate": (today + timedelta(weeks=weeks)).isoformat()
        if contract > TARGET_FUNCTION_CONTRACT else today.isoformat(),
    }
    STATE.write_text(json.dumps(state, indent=2, ensure_ascii=False) + "\n")
    return state


def main():
    current = totals()
    state = load_state()
    if "--update" in sys.argv:
        state = save_state(current)
    print("Долг линтера по правилам:")
    for rule in sorted(current):
        print(f"  {rule}: {current[rule]}")
    print(f"  всего: {sum(current.values())}")
    contract = current.get("function-contract", 0)
    print(f"function-contract: {contract} (цель {TARGET_FUNCTION_CONTRACT}, квота {WEEKLY_QUOTA}/неделю)")
    if state.get("projectedTargetDate"):
        print(f"прогноз достижения цели: {state['projectedTargetDate']}")
    if "--check" in sys.argv:
        previous = state.get("totals", {})
        grown = {rule: (previous[rule], value) for rule, value in current.items()
                 if rule in previous and value > previous[rule]}
        if grown:
            for rule, (old, new) in sorted(grown.items()):
                print(f"::error::долг {rule} вырос: {old} → {new}")
            sys.exit(1)
        print("ратчет: долг не вырос ✅")


if __name__ == "__main__":
    main()
