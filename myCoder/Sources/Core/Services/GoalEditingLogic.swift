import Foundation

/// Rules for changing a goal's title.
///
/// The title is user text: it is trimmed, it may not be empty, and it is
/// capped so a pasted paragraph cannot break the one-line card.
package enum GoalEditingLogic {

    /// Longest goal title the sidebar shows.
    package static let maxTitleLength = 200

    /// The title to store, or nil when the user gave nothing usable.
    ///
    /// - Input: `raw` — заголовок цели как ввёл пользователь.
    /// - Output: обрезанный заголовок или nil, если после trim пусто.
    /// - What: тримит пробелы и переводы строк, отбрасывает пустое и режет
    ///   до `maxTitleLength`, чтобы длинный заголовок не ломал карточку.
    /// - Dependencies: `maxTitleLength`.
    package static func normalizedTitle(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxTitleLength))
    }
}
