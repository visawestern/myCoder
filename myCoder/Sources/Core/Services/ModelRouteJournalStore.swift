import Foundation

/// Durable routing evidence per chat, kept outside credentials and model output.
package struct ModelRouteJournalStore {
    private let defaults: UserDefaults
    private let key = "com.mycoder.modelRouteJournal"
    private let maxEntriesPerSession = 50

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Appends one executed node to the selected chat's journal.
    /// - Input: `entry` — TurnRouteJournalEntry
    /// - Output: нет
    /// - What: Appends one executed node to the selected chat's journal.
    /// - Dependencies: `TurnRouteJournalEntry`
    package func append(_ entry: TurnRouteJournalEntry) {
        guard let sessionID = entry.sessionID, !sessionID.isEmpty else { return }
        var map = loadAll()
        var entries = map[sessionID] ?? []
        entries.append(entry)
        if entries.count > maxEntriesPerSession {
            entries.removeFirst(entries.count - maxEntriesPerSession)
        }
        map[sessionID] = entries
        save(map)
    }

    /// Returns the persisted graph evidence for one chat.
    /// - Input: `sessionID` — String?
    /// - Output: [TurnRouteJournalEntry]
    /// - What: Returns the persisted graph evidence for one chat.
    /// - Dependencies: `TurnRouteJournalEntry`
    package func entries(sessionID: String?) -> [TurnRouteJournalEntry] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        return loadAll()[sessionID] ?? []
    }

    /// Removes routing evidence when a chat is deleted.
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Removes routing evidence when a chat is deleted.
    /// - Dependencies: нет
    package func clear(sessionID: String) {
        var map = loadAll()
        map.removeValue(forKey: sessionID)
        save(map)
    }

    /// - Input: нет.
    /// - Output: журнал маршрутов по сессиям.
    /// - What: декодирует из defaults, пусто при отсутствии/ошибке.
    /// - Dependencies: `defaults`, `key`, `JSONDecoder`.
    private func loadAll() -> [String: [TurnRouteJournalEntry]] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: [TurnRouteJournalEntry]].self, from: data)) ?? [:]
    }

    /// - Input: журнал по сессиям.
    /// - Output: нет.
    /// - What: кодирует и пишет в defaults.
    /// - Dependencies: `defaults`, `key`, `JSONEncoder`.
    private func save(_ map: [String: [TurnRouteJournalEntry]]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: key)
    }
}
