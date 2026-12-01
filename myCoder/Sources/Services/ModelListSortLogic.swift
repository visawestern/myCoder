import Foundation

/// Сортировка списка моделей в настройках провайдера.
///
/// Ключи модели (имя, контекст, возможности) считаются один раз на модель,
/// а не на каждое сравнение: на 472 моделях OpenRouter прежний компаратор
/// делал тысячи поисков метаданных при каждой перерисовке.
enum ModelListSortLogic {
    /// Ключи сортировки одной модели.
    struct Keys {
        /// Имя без префикса провайдера (`openai/gpt-4o` → `gpt-4o`).
        let name: String
        /// Контекстное окно; −1 — неизвестно (уходит в конец).
        let context: Int
        let reasoning: Bool
        /// Поддержка инструментов; неизвестно считается «да».
        let tools: Bool
    }

    /// Сортирует id моделей.
    ///
    /// - Input: `ids` — модели; `order` — режим; `keys` — ключи модели
    ///   (вызывается ровно один раз на модель).
    /// - Output: id в порядке режима; равные — по id, порядок стабилен.
    /// - What: `name` — по имени без регистра; `context` — больший сначала;
    ///   `reasoning`/`tools` — подходящие сначала.
    /// - Dependencies: нет (чистая функция).
    static func sorted(_ ids: [String], order: ModelSortOrder, keys: (String) -> Keys) -> [String] {
        let decorated = ids.map { (id: $0, keys: keys($0)) }
        return decorated.sorted { lhs, rhs in
            switch order {
            case .name:
                let result = lhs.keys.name.localizedCaseInsensitiveCompare(rhs.keys.name)
                return result == .orderedSame ? lhs.id < rhs.id : result == .orderedAscending
            case .context:
                return lhs.keys.context == rhs.keys.context ? lhs.id < rhs.id : lhs.keys.context > rhs.keys.context
            case .reasoning:
                return lhs.keys.reasoning == rhs.keys.reasoning ? lhs.id < rhs.id : lhs.keys.reasoning
            case .tools:
                return lhs.keys.tools == rhs.keys.tools ? lhs.id < rhs.id : lhs.keys.tools
            }
        }.map(\.id)
    }
}
