import Foundation

/// Русские строки логов, хранилища, маскирования секретов, экспорта и локального API (сессия book-logs).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let logsRussian: [String: String] = [:]
}
