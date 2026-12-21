import SwiftUI

/// The shared root for an ordinary Workspace WindowGroup scene. SwiftUI
/// evaluates the state factory once for that mounted scene; the same state
/// supplies its environment and exact AppKit window-registration lease.
@MainActor
package struct WorkspaceWindowHost<Content: View>: View {
    @StateObject private var state: AppState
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
