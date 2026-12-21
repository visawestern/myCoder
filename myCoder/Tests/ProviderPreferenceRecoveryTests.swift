import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Provider preferences survive catalog changes")
struct ProviderPreferenceRecoveryTests {
    @Test("A temporary catalog fallback preserves the explicit provider and nondefault model across restart")
    func temporaryFallbackRestoresExplicitSelection() {
        let defaults = TestDefaults("catalog-selection-recovery")
        let bridge = DatabaseBridge(db: .createInMemory())
        let preferred = MimoProviderResponse(id: "fixture-primary", name: "Primary", models: [
            "a-first": MimoProviderModel(id: "a-first"),
            "z-wanted": MimoProviderModel(id: "z-wanted"),
        ])
        let fallback = MimoProviderResponse(id: "fixture-fallback", name: "Fallback", models: [
            "b-backup": MimoProviderModel(id: "b-backup"),
        ])

        let state = AppState(defaults: defaults, databaseBridge: bridge)
        // Synthetic connected server rows only: selection needs no HTTP probes.
        state.serverConnected = true
        state.serverProviders = [preferred, fallback]
        state.selectProvider(preferred.id)
        #expect(state.selectedModel == "a-first")
        state.selectModel("z-wanted")
        #expect(state.selectedModel == "z-wanted")

        state.serverProviders = [fallback]
        state.validateAndReconcileSelections()
        #expect(state.selectedProviderID == fallback.id)
        #expect(state.selectedModel == "b-backup")
        #expect(state.preferredProviderID == preferred.id)
        #expect(state.preferredModelID == "z-wanted")

        let reopened = AppState(defaults: defaults, databaseBridge: bridge)
        reopened.serverConnected = true
        reopened.serverProviders = [fallback]
        reopened.validateAndReconcileSelections()
        #expect(reopened.selectedProviderID == fallback.id)
        #expect(reopened.selectedModel == "b-backup")
        #expect(reopened.preferredProviderID == preferred.id)

        reopened.serverProviders = [fallback, preferred]
        reopened.validateAndReconcileSelections()
        #expect(reopened.selectedProviderID == preferred.id)
        #expect(reopened.selectedModel == "z-wanted")
        #expect(reopened.preferredProviderID == preferred.id)
        #expect(reopened.preferredModelID == "z-wanted")
    }
}
