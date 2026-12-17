#!/bin/bash
# Ставит pre-push хук с проверкой покрытия изменённых строк (книга, п. 6.5).
# Хук долгий (полный прогон тестов с покрытием), поэтому пропускается
# переменной MYCODER_SKIP_DIFF_COVERAGE=1.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ROOT/.git/hooks/pre-push"
cat > "$HOOK" <<'HOOK'
#!/bin/bash
# Покрытие изменённых строк перед пушем (книга, п. 6.5).
[ "${MYCODER_SKIP_DIFF_COVERAGE:-0}" = "1" ] && exit 0
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
THRESHOLD=95 ./scripts/diff-coverage.sh origin/main
HOOK
chmod +x "$HOOK"
echo "installed $HOOK"
