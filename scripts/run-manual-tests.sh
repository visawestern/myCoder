#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# run-manual-tests.sh — Условные / системные тесты (myCoderManualTests).
#
# Эти тесты ТРОГАЮТ РЕАЛЬНУЮ СИСТЕМУ и никогда не запускаются в обычном
# прогоне. Скрипт включает их явно через MYCODER_MANUAL_TESTS=1.
#
# Что нужно в зависимости от теста:
#   • реальный NSPasteboard.general (тесты буфера обмена перезапишут его!);
#   • python3 и свободные локальные порты (BrowserProcess);
#   • Xcode / sourcekit-lsp (LSP live);
#   • запущенный myCoder.app и MYCODER_LIVE_TESTS=1 (MyCoderAppLiveAPITests);
#   • уже запущенный MiMo-совместимый сервер на 127.0.0.1:8080
#     (LiveIntegrationTests, MIMO_LIVE_TESTS=1); раннер сервер не запускает;
#   • движок AntiBrowser на 127.0.0.1:5390 (MYCODER_LIVE_BROWSER=1).
#
# Примеры:
#   ./scripts/run-manual-tests.sh
#   MIMO_LIVE_TESTS=1 ./scripts/run-manual-tests.sh
#
# Передача дополнительного --filter раннеру не сужает выборку:
# SwiftPM объединяет фильтры через OR. Для одного набора передайте
# SwiftPM единственный фильтр, который включает имя тестового модуля:
#   MYCODER_MANUAL_TESTS=1 MIMO_CLIPBOARD_PROBE=1 swift test --jobs 8 \
#     --disable-sandbox --filter '^myCoderManualTests\.LiveClipboardProbeTests/'
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

export MYCODER_MANUAL_TESTS=1

echo "━━━ Manual tests enabled (MYCODER_MANUAL_TESTS=1)."
if [ "$#" -eq 0 ]; then
    # Target-module filter: the automatic target cannot slip into this run.
    swift test --jobs 8 --disable-sandbox --filter 'myCoderManualTests\.'
else
    swift test --jobs 8 --disable-sandbox --filter 'myCoderManualTests\.' "$@"
fi
