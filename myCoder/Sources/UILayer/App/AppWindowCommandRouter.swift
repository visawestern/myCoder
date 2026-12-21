import AppKit

/// Application menu actions keep their existing production endpoints, but
/// resolve the owning state from the exact key window at dispatch time.
@MainActor
package struct AppWindowCommandRouter {
    package enum Action {
        case newTask
        case showSearch
        case undoLastFileChange
    }

    private let registry: AppWindowRegistry

    /// - Input: the registry shared with the window mounts and quit coordinator.
    /// - Output: stateless command router.
    /// - What: does not remember a front window across commands.
    /// - Dependencies: AppWindowRegistry.
    package init(registry: AppWindowRegistry) {
        self.registry = registry
    }

    /// - Input: SwiftUI's focused workspace owner and the current AppKit key window.
    /// - Output: true only if both identify the same registered owner with a selected chat.
    /// - What: keeps Undo enablement and dispatch off the process-primary selection.
    /// - Dependencies: AppWindowRegistry.state, AppState.selectedSession.
    package func canUndo(focusedOwner: AppState?, forKeyWindow window: NSWindow?) -> Bool {
        guard let focusedOwner, registry.state(for: window) === focusedOwner else { return false }
        return focusedOwner.selectedSession != nil
    }

    /// - Input: action and current key window, captured on the main actor.
    /// - Output: true when dispatched to a live registered owner.
    /// - What: refuses an unknown window or undo without an active chat, without trying another owner.
    /// - Dependencies: AppWindowRegistry.state, AppState command methods.
    @discardableResult
    package func perform(_ action: Action, forKeyWindow window: NSWindow?) -> Bool {
        guard let state = registry.state(for: window) else { return false }
        switch action {
        case .newTask:
            state.startNewTask(in: state.selectedWorkspace)
        case .showSearch:
            state.showSearch = true
        case .undoLastFileChange:
            guard state.selectedSession != nil else { return false }
            state.undoLastAction()
        }
        return true
    }
}
