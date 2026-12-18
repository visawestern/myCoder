import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Persistent storage for goals (ЦЕЛЬ) at `~/.mycoder/goals.json`.
/// Mirrors the MCP/LSP registries: a small document with a list, upsert-aware,
/// date-encoded ISO8601.
package struct GoalStoreDocument: Codable, Equatable {
    package var goals: [UserGoal]

    package init(goals: [UserGoal]) {
        self.goals = goals
    }

}

package enum GoalStore {

    /// Сериализация мутаций общего goals.json: load-modify-save без неё
    /// теряет обновления, когда план пишут конкурентно верификация хода,
    /// todo-sync и оркестратор (2026-12-09).
    /// Замок без данных под `Mutex` (книга, п. 4.2): охраняет весь цикл
    /// load → изменить → save.
    private static let mutationLock = Mutex(())

    package static func storeURL(homeDirectory: URL) -> URL {
        MyCoderPaths.goalsURL(homeDirectory: homeDirectory)
    }

    package static func load(homeDirectory: URL, fileManager: FileManager = .default) -> [UserGoal] {
        let url = storeURL(homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let doc = try? decoder.decode(GoalStoreDocument.self, from: data) else {
            // Keep the unreadable file: the next save would overwrite it (F29).
            UnreadableFileQuarantine.preserve(url, fileManager: fileManager)
            return []
        }
        return doc.goals.sorted { $0.updatedAt > $1.updatedAt }
    }

    package static func save(_ goals: [UserGoal], homeDirectory: URL, fileManager: FileManager = .default) throws {
        let url = storeURL(homeDirectory: homeDirectory)
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(GoalStoreDocument(goals: goals))
        try data.write(to: url, options: .atomic)
    }

    /// Атомарная мутация одной цели: load → body → save под блокировкой.
    ///
    /// - Input: `id` цели, домашний каталог стора, менеджер файлов и тело
    ///   правки `body`.
    /// - Output: true, если цель найдена и запись выполнена; `false` для
    ///   неизвестного id.
    /// - What: единственный сериализованный путь «прочитать-изменить-
    ///   записать»; `body` НЕ должен вызывать функции `GoalStore` (иначе
    ///   дедлок нерекурсивной блокировки).
    /// - Dependencies: `mutationLock` (`Mutex`), `load`, `save`.
    @discardableResult
    package static func mutate(id: UUID, homeDirectory: URL, fileManager: FileManager = .default,
                       _ body: (inout UserGoal) -> Void) throws -> Bool {
        try mutationLock.withLock { _ in
            var goals = load(homeDirectory: homeDirectory, fileManager: fileManager)
            guard let idx = goals.firstIndex(where: { $0.id == id }) else { return false }
            body(&goals[idx])
            goals[idx].updatedAt = Date()
            try save(goals, homeDirectory: homeDirectory, fileManager: fileManager)
            return true
        }
    }

    @discardableResult
    package static func upsert(_ goal: UserGoal, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        try mutationLock.withLock { _ in
            var goals = load(homeDirectory: homeDirectory, fileManager: fileManager)
            if let idx = goals.firstIndex(where: { $0.id == goal.id }) {
                goals[idx] = goal
            } else {
                goals.append(goal)
            }
            try save(goals, homeDirectory: homeDirectory, fileManager: fileManager)
            return true
        }
    }

    @discardableResult
    package static func remove(id: UUID, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        try mutationLock.withLock { _ in
            var goals = load(homeDirectory: homeDirectory, fileManager: fileManager)
            guard let idx = goals.firstIndex(where: { $0.id == id }) else { return false }
            goals.remove(at: idx)
            try save(goals, homeDirectory: homeDirectory, fileManager: fileManager)
            return true
        }
    }

    /// Update a goal's state and touch `updatedAt`.
    @discardableResult
    package static func setState(id: UUID, state: UserGoal.State, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        try mutate(id: id, homeDirectory: homeDirectory, fileManager: fileManager) {
            $0.state = state
        }
    }

    /// Change a goal's title. An empty title or an unknown goal changes
    /// nothing — the caller gets `false` instead of a silent success.
    @discardableResult
    package static func updateTitle(id: UUID, title: String, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        guard let normalized = GoalEditingLogic.normalizedTitle(title) else { return false }
        return try mutate(id: id, homeDirectory: homeDirectory, fileManager: fileManager) {
            $0.title = normalized
        }
    }

    /// Replace a goal's plan (progress marking by the goal runner) and touch
    /// `updatedAt`.
    @discardableResult
    package static func updatePlan(id: UUID, plan: [UserGoal.PlanItem], homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        try mutate(id: id, homeDirectory: homeDirectory, fileManager: fileManager) {
            $0.plan = plan
        }
    }

    /// Переводит все активные цели в паузу (причина — только при непустом
    /// `reason`). Возвращает число переведённых целей.
    ///
    /// - Input: домашний каталог стора; необязательная причина (`lastError`);
    ///   менеджер файлов.
    /// - Output: количество поставленных на паузу целей; запись на диск —
    ///   только при изменениях.
    /// - What: единая точка для паузы при перезапуске и при выходе.
    /// - Dependencies: `load`, `save`.
    @discardableResult
    package static func pauseActiveGoals(homeDirectory: URL, reason: String? = nil,
                                fileManager: FileManager = .default) -> Int {
        mutationLock.withLock { _ in
            var goals = load(homeDirectory: homeDirectory, fileManager: fileManager)
            var changed = 0
            for idx in goals.indices where goals[idx].state == .active {
                goals[idx].state = .paused
                if let reason, !reason.isEmpty {
                    goals[idx].lastError = reason
                }
                goals[idx].updatedAt = Date()
                changed += 1
            }
            if changed > 0 {
                try? save(goals, homeDirectory: homeDirectory, fileManager: fileManager)
            }
            return changed
        }
    }

    /// Пауза активных целей при запуске: прерванная выходом/крашем цель не
    /// выполняется никем, и честное состояние — пауза, а не «Выполняется».
    ///
    /// - Input: домашний каталог стора; причина для `lastError`.
    /// - Output: количество поставленных на паузу целей.
    /// - What: делегирует `pauseActiveGoals` с причиной перезапуска.
    /// - Dependencies: `pauseActiveGoals`.
    @discardableResult
    package static func pauseActiveGoalsForLaunch(homeDirectory: URL, reason: String,
                                          fileManager: FileManager = .default) -> Int {
        pauseActiveGoals(homeDirectory: homeDirectory, reason: reason, fileManager: fileManager)
    }

    /// Record why a goal stopped (lastError) and touch `updatedAt`.
    @discardableResult
    package static func setLastError(id: UUID, error: String, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        try mutate(id: id, homeDirectory: homeDirectory, fileManager: fileManager) {
            $0.lastError = error.isEmpty ? nil : error
        }
    }
}
