import Foundation

/// Модель одной вкладки проекта в тонкой полосе над чатом.
struct ProjectTab: Equatable, Identifiable {
    let id: String
    let name: String
    let path: String
}

/// Чистая логика полосы вкладок: порядок по недавности, закрытие и
/// наследование настроек родительского чата новым чатом того же проекта.
enum ProjectTabStripLogic {
    static let maxTabs = 12
    static let canChangeBeforeFirstMessage = true

    /// Строит список вкладок в порядке недавнего использования.
    ///
    /// - Input: проекты, IDs по недавности, IDs открытых вкладок.
    /// - Output: вкладки с именем и путём.
    /// - What: берёт только открытые ID, ограничивая список `maxTabs`.
    /// - Dependencies:`Workspace`, `ProjectTab`.
    static func makeTabs(projects: [Workspace], recentIDs: [String],
                         openIDs: [String]) -> [ProjectTab] {
        let byID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var seen = Set<String>()
        let ordered = recentIDs.filter { openIDs.contains($0) && seen.insert($0).inserted }
        let leftovers = openIDs.filter { !seen.contains($0) }
        return (ordered + leftovers).prefix(maxTabs).compactMap { id in
            if id == ChatSession.standaloneProjectKey {
                return ProjectTab(id: id, name: "Без проекта", path: id)
            }
            guard let project = byID[id] else { return nil }
            return ProjectTab(id: id, name: project.name, path: project.path)
        }
    }

    /// Перемещает проект в начало списка недавних.
    static func open(recentIDs: [String], id: String) -> [String] {
        ([id] + recentIDs.filter { $0 != id }).prefix(maxTabs).map { $0 }
    }

    /// Закрывает вкладку и возвращает соседнюю для выбора.
    static func close(recentIDs: [String], selectedID: String,
                      closingID: String) -> (tabs: [String], nextSelected: String?) {
        let tabs = recentIDs.filter { $0 != closingID }
        let next = selectedID == closingID ? tabs.first : (tabs.contains(selectedID) ? selectedID : nil)
        return (tabs, next)
    }

    /// Настройки, которые наследует новый чат проекта.
    static func inheritance(from parent: ChatSession) -> NewChatInheritance {
        NewChatInheritance(directory: parent.directory, branch: parent.branch,
                           providerID: parent.providerID, modelID: parent.modelID)
    }
}

struct NewChatInheritance: Equatable {
    let directory: String
    let branch: String?
    let providerID: String?
    let modelID: String?
}
