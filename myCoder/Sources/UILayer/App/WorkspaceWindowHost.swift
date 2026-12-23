import Observation
import SwiftUI

/// Passive visibility of the left sidebar. It belongs to one mounted
/// window, never to persistence or the process-wide project/chat selection.
@MainActor
@Observable
package final class WorkspaceSidebarVisibility {
    package var isVisible = true

    package init() {}
}

/// The shared root for an ordinary Workspace WindowGroup scene. SwiftUI
/// evaluates the state factory once for that mounted scene; the same state
/// supplies its environment and exact AppKit window-registration lease.
@MainActor
package struct WorkspaceWindowHost<Content: View>: View {
    @StateObject private var state: AppState
    @State private var sidebarVisibility = WorkspaceSidebarVisibility()
    @State private var workspaceSidebar = WorkspaceSidebarPresentation()
    private let registry: AppWindowRegistry
    private let content: @MainActor (AppState) -> Content

    /// - Input: process registry, scene state factory, and window content.
    /// - Output: independent owner for the scene's view tree.
    /// - What: passes the unevaluated scene factory to SwiftUI's StateObject.
    /// - Dependencies: StateObject.
    package init(registry: AppWindowRegistry, makeState: @escaping @MainActor () -> AppState,
                 @ViewBuilder content: @escaping @MainActor (AppState) -> Content) {
        self.registry = registry
        self.content = content
        _state = StateObject(wrappedValue: makeState())
    }

    package var body: some View {
        content(state)
            .environmentObject(state)
            .environment(sidebarVisibility)
            .environment(workspaceSidebar)
            .environment(state.environment)
            .environment(state.uiServices)
            .focusedSceneObject(state)
            .background {
                AppWindowRegistration(registry: registry, state: state)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}
