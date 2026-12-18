import Foundation

import MyCoderCore
import MyCoderStorage
package enum SidebarExpansionLogic {
    /// Clicking the current row toggles; selecting a different row always
    /// expands so the user can immediately see its sessions.
    /// - Input: isAlreadySelected, isExpanded
    /// - Output: new expansion
    /// - What: toggle current, expand other
    /// - Dependencies: none
    package static func nextState(isAlreadySelected: Bool, isExpanded: Bool) -> Bool {
        isAlreadySelected ? !isExpanded : true
    }

    /// Переключение на чат в другом проекте раскрывает этот проект, но НЕ
    /// схлопывает остальные: раскрытие — пользовательское состояние, а не
    /// «аккордеон с одним открытым». Иначе при каждом переходе между
    /// проектами предыдущий список чатов исчезал.
    /// - Input: workspaceID, selectedID, isExpanded
    /// - Output: Bool
    /// - What: never collapses other sections
    /// - Dependencies: none
    package static func stateAfterSelection(workspaceID: String,
                                    selectedID: String?,
                                    isExpanded: Bool) -> Bool {
        workspaceID == selectedID ? true : isExpanded
    }
}

/// Persistence for expanded sub-agent lists in the sidebar. Chat ids live in
/// their own namespace so a chat id can never collide with a project id.
package enum SidebarChatExpansionStore {
    package static let defaultsKey = MyCoderDefaults.key("expandedSidebarChatIDs")

    /// - Input: id
    /// - Output: namespaced key
    /// - What: chat namespace for persistence
    /// - Dependencies: none
    package static func chatKey(_ id: String) -> String { "chat:\(id)" }

    /// - Input: `defaults`.
    /// - Output: множество раскрытых id.
    /// - What: читает сохранённый массив.
    /// - Dependencies: `defaultsKey`.
    package static func load(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    /// - Input: `ids`; `defaults`.
    /// - Output: нет.
    /// - What: пишет отсортированный массив под ключом.
    /// - Dependencies: `defaultsKey`.
    package static func save(_ ids: Set<String>, defaults: UserDefaults = .standard) {
        defaults.set(Array(ids).sorted(), forKey: defaultsKey)
    }
}
