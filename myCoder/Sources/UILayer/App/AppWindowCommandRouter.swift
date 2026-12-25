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
    private let admitsScene: @MainActor (NSWindow, AppState) -> Bool
    private let admitsSharedPresentation: @MainActor (NSWindow, AppState) -> Bool

    /// - Input: the existing window registry, ordinary selection and shared-modal admission.
    /// - Output: stateless command router with the original destinations.
    /// - What: a matching secondary cannot open a process-primary shared modal.
    /// - Dependencies: AppWindowRegistry and the caller's exact scene admission.
    package init(registry: AppWindowRegistry,
                 admitsScene: @escaping @MainActor (NSWindow, AppState) -> Bool = { _, _ in true },
                 admitsSharedPresentation: @escaping @MainActor (NSWindow, AppState) -> Bool = { _, _ in true }) {
        self.registry = registry
        self.admitsScene = admitsScene
        self.admitsSharedPresentation = admitsSharedPresentation
    }

    /// - Input: the captured native command window.
    /// - Output: its existing state only while the current scene is admitted.
    /// - What: a registered process state alone is not a scene selection receipt.
    /// - Dependencies: exact registry identity and scene admission.
    private func admittedState(for window: NSWindow?) -> AppState? {
        guard let window, let state = registry.state(for: window),
              admitsScene(window, state), registry.state(for: window) === state else { return nil }
        return state
    }

    /// - Input: SwiftUI's focused workspace owner and the current AppKit key window.
    /// - Output: true only if both identify the same registered owner with a selected chat.
    /// - What: keeps Undo enablement and dispatch off the process-primary selection.
    /// - Dependencies: AppWindowRegistry.state, AppState.selectedSession.
    package func canUndo(focusedOwner: AppState?, forKeyWindow window: NSWindow?) -> Bool {
        guard let focusedOwner, admittedState(for: window) === focusedOwner else { return false }
        return focusedOwner.selectedSession != nil
    }

    /// - Input: action and current key window, captured on the main actor.
    /// - Output: true when dispatched to a live registered owner.
    /// - What: refuses an unknown window or undo without an active chat, without trying another owner.
    /// - Dependencies: AppWindowRegistry.state, AppState command methods.
    @discardableResult
    package func perform(_ action: Action, forKeyWindow window: NSWindow?) -> Bool {
        guard let window, let state = admittedState(for: window) else { return false }
        switch action {
        case .newTask:
            state.startNewTask(in: state.selectedWorkspace)
        case .showSearch:
            guard admitsSharedPresentation(window, state), registry.state(for: window) === state else { return false }
            state.showSearch = true
        case .undoLastFileChange:
            guard state.selectedSession != nil else { return false }
            state.undoLastAction()
        }
        return true
    }
}
