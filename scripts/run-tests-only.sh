#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# run-tests-only.sh — Автоматические тесты ОТДЕЛЬНО от сборки приложения.
#
# По умолчанию запускает автоматические цели: MyCoderCoreTests,
# MyCoderStorageTests, MyCoderServicesExecutionTests,
# MyCoderServicesLoggingTests, MyCoderServicesTests, MyCoderLintTests и myCoderTests
# (детерминированные, изолированные unit/integration-тесты). Системные и
# живые тесты живут в `myCoderManualTests` и здесь не участвуют.
#
# Только один модуль, без сборки UI и приложения:
#   swift test --filter 'MyCoderCoreTests\.'
#
# Быстрый прогон с фильтром (например, только новые тесты):
#   ./scripts/run-tests-only.sh --filter ModelPickerRowMetadata
#   ./scripts/run-tests-only.sh --skip-build
#
# ВНИМАНИЕ: SwiftPM компилирует все тестовые модули даже с --filter —
# это свойство SPM, поэтому первый прогон всё равно долгий; повторные
# прогоны инкрементальные и быстрые.
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

# Filter by target module: `<Target>.<Suite>` is matched by SwiftPM.
# Extra args (--skip-build, --filter ...) are appended.
AUTOMATIC_TARGETS='MyCoderCoreTests|MyCoderStorageTests|MyCoderServicesExecutionTests|MyCoderServicesLoggingTests|MyCoderServicesTests|MyCoderLintTests|myCoderTests'
swift test --jobs 8 --disable-sandbox --filter "^($AUTOMATIC_TARGETS)\\." "$@"
