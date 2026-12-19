import Foundation

/// Таксономия бэкендов, с которыми работают интеграционные тесты.
///
/// Классы (по именам Suite, фильтрация через `swift test --filter`):
/// - `LiveOpenAICompatibleModelTests` — удалённый OpenAI-совместимый провайдер;
/// - `LiveIntegrationTests` — MiMo Serve;
/// - все остальные — unit (без внешних зависимостей).
///
/// STRATA сознательно НЕ поддержана (пользователь: «мой ноутбук не потянет»).
enum BackendKind {
    static let openAICompatible = "backend.openAICompatible"
    static let mimoServe = "backend.mimoServe"
    static let system = "backend.system"
    static let requiresNetwork = "backend.requiresNetwork"
}

/// Единый opt-in-флаг для живых интеграционных тестов.
/// Запуск: MIMO_LIVE_TESTS=1 swift test
var liveTestsEnabled: Bool {
    ["MIMO_LIVE_TESTS", "MYCODER_LIVE_TESTS"].contains {
        ProcessInfo.processInfo.environment[$0] == "1"
    }
}
