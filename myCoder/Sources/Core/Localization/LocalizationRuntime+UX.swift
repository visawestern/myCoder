import Foundation

/// Русские строки консоли чата, индикатора провайдера и результатов хода (сессия book-ux).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let uxRussian: [String: String] = [:]
}
