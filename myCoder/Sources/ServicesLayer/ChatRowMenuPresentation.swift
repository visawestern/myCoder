import MyCoderCore

/// A selectable copy item for either kind of sidebar row. It carries the row
/// identity rather than a display title or namespaced pin identifier.
package struct ChatRowMenuCopyAction: Sendable {
    private let sessionID: String

    /// - Input: the session represented by a project row.
    /// - Output: its copy action.
    /// - What: keeps the session ID, not a workspace ID or title.
    /// - Dependencies: `ChatSession.id`.
    package static func project(_ session: ChatSession) -> Self {
        Self(sessionID: session.id)
    }

    /// - Input: the represented standalone row.
    /// - Output: its copy action.
    /// - What: keeps the row ID rather than its pin key or display title.
    /// - Dependencies: `SidebarProjectlessChatNode.id`.
    package static func projectless(_ node: SidebarProjectlessChatNode) -> Self {
        Self(sessionID: node.id)
    }

    /// - Input: the language used by the sidebar.
    /// - Output: the existing localized caption for copying a chat ID.
    /// - What: both row types present the same copy action.
    /// - Dependencies: `LocalizationRuntime.t`.
    package func title(language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        LocalizationRuntime.t("Copy chat ID", language: language)
    }

    /// - Input: the caller's existing clipboard writer.
    /// - Output: none.
    /// - What: forwards the exact row ID only when selected.
    /// - Dependencies: none; the caller chooses the destination.
    @MainActor
    package func perform(write: @MainActor (String) -> Void) {
        write(sessionID)
    }
}

/// Пункт полного меню строки чата. Чистая модель: состав меню покрыт
/// тестами без SwiftUI.
package enum ChatRowMenuItem: Equatable, Hashable {
    case rename
    case shareTranscript
    case copyID
    case exportTranscript
    case divider
    case showInFinder
    case newTask
    case archive
    case pin
    case delete
}

/// Состав меню: один список для обеих строк сайдбара. Owner report
/// 2026-12-14 — у чата без проекта правый клик показывал только
/// «Copy chat ID»/«Pin», без удаления и прочих действий.
package enum ChatRowMenuLogic {
    /// - Input: есть ли папка для Finder, доступен ли «New task» (workspace),
    ///   можно ли пинить чат.
    /// - Output: пункты в порядке отображения; `delete` всегда последний.
    /// - What: чистая сборка списка — без SwiftUI и AppState.
    /// - Dependencies: нет.
    package static func items(hasFinderTarget: Bool,
                      hasNewTask: Bool,
                      canPin: Bool) -> [ChatRowMenuItem] {
        var items: [ChatRowMenuItem] = [
            .rename, .shareTranscript, .copyID, .exportTranscript
        ]
        if hasFinderTarget || hasNewTask {
            items.append(.divider)
            if hasFinderTarget { items.append(.showInFinder) }
            if hasNewTask { items.append(.newTask) }
        }
        items.append(.archive)
        if canPin { items.append(.pin) }
        items.append(.divider)
        items.append(.delete)
        return items
    }
}
