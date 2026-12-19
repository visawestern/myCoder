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
# Один или несколько автоматических модулей, каждый в своём кэше:
#   ./scripts/run-tests-only.sh --module MyCoderCoreTests
#   ./scripts/run-tests-only.sh --module MyCoderServicesTests --filter TurnToolContractTests
# Для одной библиотеки без тестов: swift build --target MyCoderServices
#
# Быстрый прогон с фильтром (например, только новые тесты):
#   ./scripts/run-tests-only.sh --filter ModelPickerRowMetadata
#   ./scripts/run-tests-only.sh --skip-build
#
# Без --module SwiftPM собирает все тестовые цели даже при --filter.
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

# Filter by target module: `<Target>.<Suite>` is matched by SwiftPM.
# Extra args (--skip-build, --filter ...) are appended.
AUTOMATIC_TARGETS='MyCoderCoreTests|MyCoderStorageTests|MyCoderServicesExecutionTests|MyCoderServicesLoggingTests|MyCoderServicesTests|MyCoderLintTests|myCoderTests'
if [[ "${1:-}" == --module ]]; then
    if [[ ! "${2:-}" =~ ^($AUTOMATIC_TARGETS)(,($AUTOMATIC_TARGETS))*$ ]]; then
        echo "Выберите тестовый модуль: $AUTOMATIC_TARGETS" >&2
        exit 2
    fi
    IFS=',' read -r -a modules <<< "$2"
    shift 2
    seen=','
    for target in "${modules[@]}"; do
        case "$seen" in
            *",$target,"*) continue ;;
        esac
        seen="$seen$target,"
        "$SCRIPT_DIR/test-module.sh" "$target" --jobs 8 "$@"
    done
    exit 0
fi
swift test --jobs 8 --disable-sandbox --filter "^($AUTOMATIC_TARGETS)\\." "$@"
