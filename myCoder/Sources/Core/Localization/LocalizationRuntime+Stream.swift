import Foundation

/// Русские строки стрима, лимита вывода, тишины соединения и живой карточки вызова инструмента (сессия book-stream).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let streamRussian: [String: String] = [
        "Delegation is disabled in %@ mode. Switch to %@ to use subagents.":
            "В режиме «%@» делегирование отключено. Чтобы использовать субагентов, переключитесь в режим «%@».",
        "Delegation is unavailable on this provider: the work runs in this agent without subagents.":
            "У этого провайдера делегирование недоступно. Работу выполнит текущий агент без субагентов.",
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
        "Stream ended: %@ · last byte %@": "Поток завершён: %@ · последний байт %@",
        "Stream ended: %@ · no bytes received": "Поток завершён: %@ · данные не поступали",
        "Cancelled by user": "Отменено пользователем",
        "Reconnect requested by user": "Переподключение по запросу пользователя",
        "Stream read error": "Ошибка чтения потока",
        "Connection ended before the reply was confirmed. Partial response retained; retry explicitly.":
            "Соединение завершилось до подтверждения ответа. Полученная часть сохранена; повторите запрос вручную.",
        "SSE error": "Ошибка SSE",
        "The provider reported a stream error. The answer may be incomplete.":
            "Провайдер сообщил об ошибке потока. Ответ может быть неполным.",
        "Stream ended: %@ (last byte %@ s ago, %@ chars received)":
            "Поток завершён: %@ (последний байт %@ назад, получено символов: %@)",
    ]
}
