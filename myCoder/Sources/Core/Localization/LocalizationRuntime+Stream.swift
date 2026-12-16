import Foundation

/// Русские строки стрима, лимита вывода, тишины соединения и живой карточки вызова инструмента (сессия book-stream).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let streamRussian: [String: String] = [:]
}
