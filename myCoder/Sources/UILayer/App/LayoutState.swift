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

    /// - Input: правая панель, которую нужно показать, либо скрытое состояние.
    /// - Output: одно изменение, видимое наблюдателям раскладки.
    /// - What: переключает панели без промежуточного состояния «открыты обе».
    /// - Dependencies: UserDefaults, Observation.
    private func updateRightPane(_ pane: RightPane) {
        guard rightPane != pane else { return }
        let wasShowingProjects = rightPane == .projects
        rightPane = pane
        if wasShowingProjects != showGoal {
            defaults.set(showGoal, forKey: Self.showGoalKey)
        }
    }

    /// Где показывать консоль: справа в сайдбаре или внизу с терминалом.
    package var consolePlacement: ConsolePlacement = .rightSidebar {
        didSet { defaults.set(consolePlacement.rawValue, forKey: Self.consolePlacementKey) }
    }
    package var sidebarVisible = true

    package static let showGoalKey = "com.mycoder.showGoal"
    package static let consolePlacementKey = "com.mycoder.consolePlacement"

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
        showGoal = defaults.bool(forKey: Self.showGoalKey)
        consolePlacement = ConsolePlacement(
            rawValue: defaults.string(forKey: Self.consolePlacementKey) ?? "") ?? .rightSidebar
    }
}
