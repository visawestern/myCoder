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
        // Книга, п. 1.3: три вида тишины стрима и переподключение после обрыва.
        "Model is silent for %@ — connection alive (keep-alive only)":
            "Модель молчит %@ — соединение живо (приходят только keep-alive)",
        "No data for %@": "Нет данных %@",
        "Connection is silent": "Соединение молчит",
        "The connection has been silent for %@: keep waiting or reconnect now?":
            "Соединение молчит уже %@: ждать дальше или переподключиться сейчас?",
        "Keep waiting": "Ждать дальше",
        "Reconnect now": "Переподключить сейчас",
        "Connection dropped without [DONE] — reconnecting in %@ s (attempt %@)":
            "Соединение оборвалось без [DONE] — переподключение через %@ с (попытка %@)",
        "Reconnecting to the provider now (requested)": "Переподключаюсь к провайдеру сейчас (по запросу)",
        "Stream ended: %@ (last byte %@ s ago, %@ chars received)":
            "Поток завершён: %@ (последний байт %@ назад, получено символов: %@)",
    ]
}
