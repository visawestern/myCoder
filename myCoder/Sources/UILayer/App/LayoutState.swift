import Foundation
import Observation

import MyCoderCore

/// Раскладка окна (книга, п. 3.2): панели, консоль, сайдбар. Отдельный
/// владелец состояния вместо полей `AppState`: представление перерисовывается
/// только когда меняется прочитанное им поле (`@Observable`), а не при любом
/// изменении приложения.
///
/// Правая сторона окна — либо «Проекты» (`showGoal`), либо консоль
/// чата (`consoleVisible`); левый сайдбар от них не зависит (владелец 17.12).
@MainActor
@Observable
package final class LayoutState {
    /// Куда сохранять выбор раскладки (тесты дают свой домен).
    @ObservationIgnored package var defaults: UserDefaults
    @ObservationIgnored package var persistence: WorkspaceWindowPersistenceScope = .primary

    private enum RightPane {
        case hidden
        case projects
        case console
    }

    package var showTerminal = false
    private var rightPane: RightPane = .hidden

    package var showGoal: Bool {
        get { rightPane == .projects }
        set {
            if newValue { updateRightPane(.projects) }
            else if rightPane == .projects { updateRightPane(.hidden) }
        }
    }

    package var consoleVisible: Bool {
        get { rightPane == .console }
        set {
            if newValue { updateRightPane(.console) }
            else if rightPane == .console { updateRightPane(.hidden) }
        }
    }

    package enum ConsoleActivation {
        case toolbar(hasSelectedChat: Bool)
        case generationIndicator
    }

    /// - Input: the control the user activated.
    /// - Output: the same exclusive right-pane transition as a console visibility write.
    /// - What: the toolbar toggles for a selected chat; the indicator only opens, even on repeat.
    /// - Dependencies: consoleVisible.
    package func activateConsole(_ control: ConsoleActivation) {
        switch control {
        case .toolbar(let hasSelectedChat):
            guard hasSelectedChat else { return }
            consoleVisible.toggle()
        case .generationIndicator:
            consoleVisible = true
        }
    }

    /// - Input: a layout slot and a lazy read of the live selected chat identity.
    /// - Output: the chat's identity in exactly one slot, or no console.
    /// - What: keeps inactive slots from observing changes to chat selection.
    /// - Dependencies: consoleVisible, consolePlacement.
    package func consoleSessionID(
        at slot: ConsolePlacement, selectedSessionID: @autoclosure () -> String?
    ) -> String? {
        guard consoleVisible, consolePlacement == slot else { return nil }
        return selectedSessionID()
    }

    /// - Input: правая панель, которую нужно показать, либо скрытое состояние.
    /// - Output: одно изменение, видимое наблюдателям раскладки.
    /// - What: переключает панели без промежуточного состояния «открыты обе».
    /// - Dependencies: UserDefaults, Observation.
    private func updateRightPane(_ pane: RightPane) {
        guard rightPane != pane else { return }
        let wasShowingProjects = rightPane == .projects
        rightPane = pane
        if wasShowingProjects != showGoal {
            defaults.set(showGoal, forKey: key(Self.showGoalKey))
        }
    }

    /// Где показывать консоль: справа в сайдбаре или внизу с терминалом.
    package var consolePlacement: ConsolePlacement = .rightSidebar {
        didSet { defaults.set(consolePlacement.rawValue, forKey: key(Self.consolePlacementKey)) }
    }
    package var sidebarVisible = true

    package static let showGoalKey = "com.mycoder.showGoal"
    package static let consolePlacementKey = "com.mycoder.consolePlacement"

    /// - Input: the existing primary preference key.
    /// - Output: the exact historical key or its scene-local counterpart.
    /// - What: keeps secondary layout writes out of the first window's defaults.
    /// - Dependencies: WorkspaceWindowPersistenceScope.
    private func key(_ original: String) -> String {
        switch persistence {
        case .primary: return original
        case .scene(let id): return "com.mycoder.window.\(id.uuidString.lowercased())." + original
        }
    }

    /// - Input: домен настроек.
    /// - Output: раскладка по умолчанию (без чтения сохранённого).
    /// - What: сохранённые значения читает `restore()`.
    /// - Dependencies: нет.
    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: восстанавливает сохранённые «Проекты» и место консоли.
    /// - Dependencies: `defaults`.
    package func restore() {
        showGoal = defaults.bool(forKey: key(Self.showGoalKey))
        consolePlacement = ConsolePlacement(
            rawValue: defaults.string(forKey: key(Self.consolePlacementKey)) ?? "") ?? .rightSidebar
    }
}
