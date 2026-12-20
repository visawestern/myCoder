import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Record only the request fields used by the assertion, not a provider response.
private actor PlannerRequestCapture {
    private(set) var roles: [[String]] = []
    private(set) var userPrompts: [String] = []

    func record(roles: [String], userPrompt: String) {
        self.roles.append(roles)
        userPrompts.append(userPrompt)
    }
}

/// M1 wiring guards: the routed send path must exist in the real composer code,
/// BEFORE the route guard, with journaling helpers, planner passthrough,
/// session cleanup and the routing menu. Source-inspection tests (audit B6
/// pattern) plus one behavior test for the planner `complete:` passthrough.
@MainActor
@Suite("Model routing wiring (M1)")
struct ModelRoutingWiringTests {

    @Test("performDirectSend branches to the routed turn before the route guard")
    func routedBranchPrecedesGuard() throws {
        let source = try RepoRoot.chatPanelSourceText
        guard let routedRange = source.range(of: "modelRoutingConfiguration.mode == .perRole"),
              let guardRange = source.range(of: "SendRouteGuard.errorMessage(for: route") else {
            Issue.record("Routed branch or route guard missing in ChatPanelView.swift")
            return
        }
        #expect(routedRange.lowerBound < guardRange.lowerBound)
        #expect(source.contains("runRoutedTurn"))
    }

    @Test("ChatPanelView keeps runRoutedTurn where the private streaming state lives")
    func runRoutedTurnInPanel() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("func runRoutedTurn"))
        // Compaction in per-role mode sends the locally collected history.
        #expect(source.contains("summaryTransport(for: route, sessionID:"))
        #expect(source.contains("routedSubagentTransport"))
        #expect(source.contains("routedPlanningComplete"))
        // Configuration reloads on every entry point that can change it.
        #expect(source.contains("reloadModelRouting"))
        #expect(source.contains("onChange(of: appState.selectedWorkspace?.path)"))
    }

    @Test("Routing helpers live in the ChatPanelView+Routing extension")
    func routingExtensionExists() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Routing.swift")
        #expect(source.contains("buildRoutedTurnSnapshot"))
        #expect(source.contains("func reloadModelRouting"))
        #expect(source.contains("routedCompactionTransport"))
        #expect(source.contains("routedPlanningComplete"))
        #expect(source.contains("routedSubagentTransport"))
        // Every routed helper journals its node, including failures.
        #expect(source.contains("recordRouteJournalEntry"))
    }

    @Test("Routed planner consumes the injected request and reply", arguments: [false, true])
    func planningServiceUsesInjectedComplete(emptyReply: Bool) async throws {
        // Even if production stops forwarding the injected closure, do not
        // allow this test to select a real configured provider.
        try #require(InternalModelStore().models.isEmpty)
        let capture = PlannerRequestCapture()
        let message = "Locate the synthetic index entry"
        let result = await TurnContextPlanningService.plan(
            message: message,
            board: ContextBoard(projectPath: "/nonexistent-routing-test", entries: [], builtAt: Date()),
            memories: [],
            records: [],
            priorTurns: [],
            ledger: nil,
            complete: { messages in
                await capture.record(roles: messages.map(\.role), userPrompt: messages.last?.content ?? "")
                return emptyReply ? "{}" : #"{"terms":["fixture anchor"]}"#
            }
        )
        let roles = await capture.roles
        let prompts = await capture.userPrompts
        #expect(roles == [["system", "user"]])
        let userPrompt = try #require(prompts.first)
        #expect(userPrompt.contains(message))
        if emptyReply {
            #expect(result.status == .fallback(reason: "empty internal plan"))
            #expect(result.plan == nil)
        } else {
            guard case .local = result.status else {
                Issue.record("Injected completion must produce the local plan")
                return
            }
            #expect(result.plan?.terms == ["fixture anchor"])
        }
    }

    @Test("Successful sidebar chat deletion clears only that chat's routing metadata")
    func deleteSessionCleansRoutingState() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+SessionRowActions.swift")
        let declaration = try #require(source.range(of: "func deleteSessionInDatabaseUI(id: String) {"))
        let remainder = source[declaration.upperBound...]
        let end = try #require(remainder.range(of: "\n    }"))
        let body = remainder[..<end.lowerBound]

        let deleteGuard = "guard db.deleteSession(id: id) else { return }"
        #expect(body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(deleteGuard))
        #expect(body.contains("ModelRouteJournalStore().clear(sessionID: id)"))
        #expect(body.contains("ModelRoutingStore().clearChat(sessionID: id)"))
        #expect(body.contains("modelRouteJournal.contains(where: { $0.sessionID == id })"))
    }

    @Test("Routing menu is wired into the composer input controls")
    func menuWiredIntoInputControls() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        #expect(source.contains("ModelRoutingMenu()"))
    }

    @Test("Routing menu exposes mode, scope, roles, warnings, bulk actions and journal")
    func menuCoversChecklist() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelRoutingMenu.swift")
        #expect(source.contains("Применить ко всем"))
        #expect(source.contains("Сбросить к единой"))
        #expect(source.contains("chainPreview"))
        #expect(source.contains("modelRoutingUsesMultipleProviders"))
        #expect(source.contains("modelRouteJournal"))
        #expect(source.contains("catalogVisionSupport"))
        // Capability badges come from the catalog, never from the model name.
        #expect(source.contains("ModelMetadataResolver.resolve"))
        // Pre-send warnings for shapes that cannot execute.
        #expect(source.contains("unresolved"))
    }
}
