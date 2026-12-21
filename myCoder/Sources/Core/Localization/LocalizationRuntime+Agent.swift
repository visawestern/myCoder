import Foundation

/// Русские строки контракта хода, плана, контекста и системного промпта (сессия book-agent).
/// Отдельный файл на область — параллельные ветки не конфликтуют в общем словаре.
/// Подключён в `LocalizationRuntime.t` после словаря панелей.
extension LocalizationRuntime {
    package static let agentRussian: [String: String] = [
        // Ремонт вызовов инструментов в консоли чата (книга, п. 2.4).
        "internal model": "внутренняя модель",
        "Tool calls role": "роль «Tool calls»",
        "🛠 repair started: %@ — the tool call in the reply could not be parsed":
            "🛠 ремонт начат: %@ — вызов инструмента в ответе не разобрался",
        "🛠 repair skipped: %@ — the reply was cut by the output limit, the block is incomplete":
            "🛠 ремонт пропущен: %@ — ответ оборван лимитом вывода, блок неполный",
        "🛠 repair done: %@ → %@ call(s) in %@ s": "🛠 ремонт готов: %@ → вызовов: %@ за %@ с",
        "🛠 repair done: %@ → no calls in %@ s": "🛠 ремонт готов: %@ → вызовов нет, %@ с",
        "🛠 %@: repair timeout %@ s (spent %@ s) — the turn continues with a hint to the model":
            "🛠 %@: таймаут ремонта %@ с (прошло %@ с) — ход продолжается с подсказкой модели",
        " · limit per internal request": " · лимит на один внутренний запрос",
        "🛠 repair failed: %@ in %@ s: %@": "🛠 ремонт не удался: %@ за %@ с: %@",
        " · turns with repair by requested model %@: %@": " · ходов с ремонтом по исходной модели %@: %@",
        " · turns with repair by responding provider/model %@: %@":
            " · ходов с ремонтом по ответившим провайдеру/модели %@: %@",
    ]
}
