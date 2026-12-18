import Foundation

/// Русские строки стрима, лимита вывода, тишины соединения и живой карточки вызова инструмента (сессия book-stream).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let streamRussian: [String: String] = [
        // Книга, п. 8.2: строка консоли о первом внешнем источнике хода.
        "External source %@ was read: its text is marked untrusted; changes need your approval until this turn ends":
            "Прочитан внешний источник %@: его текст помечен недоверенным; изменения до конца хода — только с вашего одобрения",
        // Книга, п. 1.2: причины повтора веб-пути в общей строке повтора.
        "Kimi is overloaded (busy notice dismissed)": "Kimi перегружен (окно занятости закрыто)",
        "Kimi quota is still exhausted": "Квота Kimi всё ещё исчерпана",
        "The provider failed to generate a response": "Провайдер не сгенерировал ответ",
    ]
}
