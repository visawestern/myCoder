import Foundation

/// Русские строки консоли чата, индикатора провайдера и результатов хода (сессия book-ux).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let uxRussian: [String: String] = [
        // Консоль чата: история прошлых запусков, чипы, файл лога (книга, п. 7.2).
        "before restart": "до перезапуска",
        "this run": "этот запуск",
        "Requests": "Запросы",
        "Responses": "Ответы",
        "Warnings": "Предупреждения",
        "Errors": "Ошибки",
        "Other": "Прочее",
        "Open log file": "Открыть файл лога",
        "Console history could not be read: %@": "Не удалось прочитать историю консоли: %@",
        "Draft not saved. Copy important text before quitting.":
            "Черновик не сохранён. Скопируйте важный текст перед выходом.",
        "Retry draft save": "Сохранить черновик ещё раз",
        "The original chat or model changed. The draft was not sent.": "Исходный чат или модель изменились. Черновик не отправлен.",
        "A draft was held before sending.": "Черновик сохранён до отправки.",
        "The request was saved in its original chat but was not sent. Review it before sending again.":
            "Запрос сохранён в исходном чате, но не отправлен. Проверьте его перед повторной отправкой.",
        "Restore draft": "Восстановить черновик",
        "Some message changes were not saved. Copy important text before closing the chat.":
            "Не удалось сохранить некоторые изменения сообщений. Скопируйте важный текст перед закрытием чата."
    ]
}
