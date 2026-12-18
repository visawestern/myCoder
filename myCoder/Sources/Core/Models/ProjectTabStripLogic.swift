import Foundation

/// Модель одной вкладки проекта в тонкой полосе над чатом.
package struct ProjectTab: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let path: String

    package init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }
}

/// Чистая логика полосы вкладок: порядок по недавности, закрытие и
/// наследование настроек родительского чата новым чатом того же проекта.
package enum ProjectTabStripLogic {
    package static let maxTabs = 12
    package static let canChangeBeforeFirstMessage = true

    /// Строит список вкладок в порядке недавнего использования.
    ///
    /// - Input: проекты, IDs по недавности, IDs открытых вкладок и
    ///   локализованное имя вкладки «без проекта» (по умолчанию `L.t`).
    /// - Output: вкладки с именем и путём.
    /// - What: берёт только открытые ID, ограничивая список `maxTabs`.
    ///   Повторяющийся id проекта не роняет построение: берётся первый.
    /// - Dependencies:`Workspace`, `ProjectTab`.
    package static func makeTabs(projects: [Workspace], recentIDs: [String],
                         openIDs: [String],
                         standaloneName: String = L.t("No project")) -> [ProjectTab] {
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return orderedOpenIDs(openIDs: openIDs, recentIDs: recentIDs).prefix(maxTabs).compactMap { id in
            if id == ChatSession.standaloneProjectKey {
                return ProjectTab(id: id, name: standaloneName, path: id)
            }
            guard let project = byID[id] else { return nil }
            return ProjectTab(id: id, name: project.name, path: project.path)
        }
    }

    /// Открытые вкладки по недавности: сначала те, что есть в недавних (в их
    /// порядке), затем остальные открытые в порядке открытия.
    /// - Input: `openIDs` — [String], `recentIDs` — [String]
    /// - Output: [String]
    /// - What: Открытые вкладки по недавности: сначала те, что есть в недавних (в их порядке), затем остальные открытые в порядке открытия.
    /// - Dependencies: нет
    package static func orderedOpenIDs(openIDs: [String], recentIDs: [String]) -> [String] {
        var seen = Set<String>()
        let ordered = recentIDs.filter { openIDs.contains($0) && seen.insert($0).inserted }
        let leftovers = openIDs.filter { seen.insert($0).inserted }
        return ordered + leftovers
    }

    /// Перемещает проект в начало списка недавних.
    /// - Input: `recentIDs` — [String], `id` — String
    /// - Output: [String]
    /// - What: Перемещает проект в начало списка недавних.
    /// - Dependencies: нет
    package static func open(recentIDs: [String], id: String) -> [String] {
        ([id] + recentIDs.filter { $0 != id }).prefix(maxTabs).map { $0 }
    }

    /// Закрывает вкладку и возвращает соседнюю для выбора.
    ///
    /// - Input: открытые вкладки, недавние (ограничены `maxTabs`), выбранная
    ///   и закрываемая вкладки.
    /// - Output: новые открытые и недавние списки и вкладка для выбора.
    /// - What: убирает id из обоих списков независимо (открытые вкладки,
    ///   выпавшие из недавних, не теряются). Если закрыта выбранная —
    ///   следующей становится открытая вкладка по недавности; иначе выбранная
    ///   остаётся (если открыта). Последняя закрытая вкладка → `nil`.
    /// - Input: `openIDs` — [String], `recentIDs` — [String], `selectedID` — String, `closingID` — String
    /// - Output: (openIDs: [String], recentIDs: [String], nextSelected: String?)
    /// - What: Закрывает вкладку и возвращает соседнюю для выбора.
    /// - Dependencies: нет
    package static func close(openIDs: [String], recentIDs: [String], selectedID: String,
                      closingID: String) -> (openIDs: [String], recentIDs: [String], nextSelected: String?) {
        let open = openIDs.filter { $0 != closingID }
        let recent = recentIDs.filter { $0 != closingID }
        let next = selectedID == closingID
            ? orderedOpenIDs(openIDs: open, recentIDs: recent).first
            : (open.contains(selectedID) ? selectedID : nil)
        return (open, recent, next)
    }

    /// Настройки, которые наследует новый чат проекта.
    /// - Input: `parent` — ChatSession
    /// - Output: NewChatInheritance
    /// - What: Настройки, которые наследует новый чат проекта.
    /// - Dependencies: `ChatSession`, `NewChatInheritance`
    package static func inheritance(from parent: ChatSession) -> NewChatInheritance {
        NewChatInheritance(directory: parent.directory, branch: parent.branch,
                           providerID: parent.providerID, modelID: parent.modelID)
    }
}

package struct NewChatInheritance: Equatable {
    package let directory: String
    package let branch: String?
    package let providerID: String?
    package let modelID: String?

    package init(directory: String, branch: String? = nil, providerID: String? = nil, modelID: String? = nil) {
        self.directory = directory
        self.branch = branch
        self.providerID = providerID
        self.modelID = modelID
    }
}
