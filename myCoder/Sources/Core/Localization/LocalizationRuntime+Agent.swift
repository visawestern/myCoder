import Foundation

/// Русские строки контракта хода, плана, контекста и системного промпта (сессия book-agent).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let agentRussian: [String: String] = [:]
}
