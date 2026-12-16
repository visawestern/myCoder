import Foundation

/// Русские строки тестовой инфраструктуры, CI и документации (сессия book-tests).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let qualityRussian: [String: String] = [:]
}
