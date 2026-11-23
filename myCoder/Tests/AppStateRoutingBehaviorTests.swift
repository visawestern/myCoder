import Foundation
import Testing
@testable import myCoder

/// Behavioral coverage of the `AppState+Routing` helpers (M1 router state).
/// Source-inspection wiring tests exist in `ModelRoutingWiringTests`; these
/// exercise the real functions with an isolated UserDefaults domain — no
/// network, no real database.
@MainActor
@Suite("AppState routing — поведение хелперов")
struct AppStateRoutingBehaviorTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "routing-behavior-\(UUID().uuidString)")!)
    }

    @Test("roleTransportContext: значения из состояния без учетных данных")
    func roleTransportContextReflection() {
        let state = makeState()
        state.serverConnected = true
        let ctx = state.roleTransportContext(agentMode: .plan)
        #expect(ctx.serverConnected == true)
        #expect(ctx.agentMode == .plan)
        #expect(ctx.customProviders.isEmpty)
        #expect(ctx.serverProviders.isEmpty)
        // Default uses the state's own agentMode.
        #expect(state.roleTransportContext().agentMode == state.agentMode)
    }

    @Test("primaryModelAssignment: текущий выбор + параметры вызова")
    func primaryAssignment() {
        let state = makeState()
        state.selectedProviderID = "p-custom"
        let assignment = state.primaryModelAssignment()
        #expect(assignment.providerID == "p-custom")
        #expect(assignment.modelID == state.effectiveSelectedModel())
    }

    @Test("catalogVisionSupport: override/метаданные/отсутствие → Bool?")
    func catalogVision() {
        let state = makeState()
        let assignment = ModelAssignment(providerID: "p-unknown-\(UUID().uuidString)",
                                         modelID: "m-unknown-\(UUID().uuidString)")
        // Uncatalogued model with no override → nil (never a name-based guess).
        #expect(state.catalogVisionSupport(for: assignment) == nil)
    }

    @Test("modelRoutingShortLabel: оба режима")
    func shortLabel() {
        let state = makeState()
        let single = state.modelRoutingShortLabel()
        #expect(!single.isEmpty)

        state.modelRoutingConfiguration = ModelRoutingConfiguration(
            mode: .perRole,
            assignments: [.dispatch: ModelAssignment(providerID: "p", modelID: "m")]
        )
        let perRole = state.modelRoutingShortLabel()
        #expect(!perRole.isEmpty)
        #expect(perRole != single)
    }

    @Test("modelRoutingUsesMultipleProviders: один провайдер → false")
    func multipleProviders() {
        let state = makeState()
        // Single mode always uses one provider.
        #expect(state.modelRoutingUsesMultipleProviders() == false)
    }

    @Test("recordRouteJournalEntry: запись попадает в журнал выбранного чата")
    func journalEntry() {
        let state = makeState()
        let sessionID = "chat-\(UUID().uuidString)"
        state.selectedSession = ChatSession(id: sessionID, title: "t", directory: "/tmp")
        let entry = TurnRouteJournalEntry(
            id: "e1", sessionID: sessionID, role: .dispatch,
            assignment: ModelAssignment(providerID: "p", modelID: "m"),
            startedAt: Date(), finishedAt: Date(), inputArtifacts: [], result: "ok"
        )
        state.recordRouteJournalEntry(entry)
        #expect(state.modelRouteJournal.contains(where: { $0.id == "e1" }))

        // Entry for another chat does not leak into the selected chat's journal.
        let other = TurnRouteJournalEntry(
            id: "e2", sessionID: "other-\(UUID().uuidString)", role: .dispatch,
            assignment: ModelAssignment(providerID: "p", modelID: "m"),
            startedAt: Date(), finishedAt: Date(), inputArtifacts: [], result: "ok"
        )
        state.recordRouteJournalEntry(other)
        #expect(!state.modelRouteJournal.contains(where: { $0.id == "e2" }))
    }
}
