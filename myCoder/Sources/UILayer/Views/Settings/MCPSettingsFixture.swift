import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Actual mounted controls in an isolated, synthetic MCP settings window.
package enum MCPSettingsFixtureStage: Hashable {
    case shell, search, snapshotLoading, catalogLoading, card(String), dependency(String)
}

@MainActor
package struct MCPSettingsFixture {
    let home: URL
    let language = AppLanguage.english
    let palette = SkillCatalogReferencePalette(textPrimary: .black, textSecondary: .gray,
        textMuted: .gray, surface: .white, border: .gray)
    let session: MCPSettingsDependencySession
    let loadSnapshot: @MainActor () async -> MCPSettingsSnapshot?
    let loadCatalog: @MainActor () async throws -> AgentResourceCatalogDocument
    let resolve: @Sendable ([String]) async throws -> MCPSettingsDependencySession.Results
    let present: @MainActor (MCPSettingsFixtureStage, CGSize, Bool) -> Void
    let query: @MainActor (Binding<String>) -> Void
    let refresh: @MainActor (PrimitiveButtonStyleConfiguration) -> Void

    init(home: URL, session: MCPSettingsDependencySession,
         loadSnapshot: @escaping @MainActor () async -> MCPSettingsSnapshot?,
         loadCatalog: @escaping @MainActor () async throws -> AgentResourceCatalogDocument,
         resolve: @escaping @Sendable ([String]) async throws -> MCPSettingsDependencySession.Results,
         present: @escaping @MainActor (MCPSettingsFixtureStage, CGSize, Bool) -> Void,
         query: @escaping @MainActor (Binding<String>) -> Void,
         refresh: @escaping @MainActor (PrimitiveButtonStyleConfiguration) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.home = home
        self.session = session
        self.loadSnapshot = loadSnapshot
        self.loadCatalog = loadCatalog
        self.resolve = resolve
        self.present = present
        self.query = query
        self.refresh = refresh
    }

    /// - Input: actual mounted view and its fixture-only presentation stage.
    /// - Output: its bounds and lifetime, not a simulated readiness flag.
    /// - What: observes local layout without native event injection.
    /// - Dependencies: SwiftUI geometry and the test recorder.
    func observed<V: View>(_ view: V, stage: MCPSettingsFixtureStage) -> some View {
        view.background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { present(stage, proxy.size, true) }
                    .onChange(of: proxy.size) { _, size in present(stage, size, true) }
                    .onDisappear { present(stage, .zero, false) }
            }
        }
    }
}

struct MCPFixtureRefreshStyle: PrimitiveButtonStyle {
    let capture: @MainActor (PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: the real refresh button's configuration.
    /// - Output: its label and a local fixture-only action witness.
    /// - What: does not trigger the button or generate an operating-system event.
    /// - Dependencies: PrimitiveButtonStyle.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { capture(configuration) }
    }
}
