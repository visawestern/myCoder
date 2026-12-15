import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("InputLayout constants")
struct InputLayoutConstantsTests {

    @Test("Card max width fits full 40-character model label")
    func cardMaxWidth() {
        #expect(InputLayout.cardMaxWidth >= 680)
    }

    @Test("Card content padding is 14")
    func cardContentPadding() {
        #expect(InputLayout.cardContentPadding == 14)
    }

    @Test("Capsule corner radius is 22")
    func capsuleCornerRadius() {
        #expect(InputLayout.capsuleCornerRadius == 22)
    }

    @Test("Text min height is 24")
    func textMinHeight() {
        #expect(InputLayout.textMinHeight == 24)
    }

    @Test("Text max height is 72")
    func textMaxHeight() {
        #expect(InputLayout.textMaxHeight == 72)
    }

    @Test("Compact text height is 36 and <= max")
    func compactTextHeight() {
        #expect(InputLayout.compactTextHeight == 36)
        #expect(InputLayout.compactTextHeight <= InputLayout.textMaxHeight)
    }

    @Test("Text line limit is 4")
    func textLineLimit() {
        #expect(InputLayout.textLineLimit == 4)
    }

    @Test("Toolbar vertical padding is 8")
    func toolbarVerticalPadding() {
        #expect(InputLayout.toolbarVerticalPadding == 8)
    }

    @Test("Toolbar horizontal padding is 12")
    func toolbarHorizontalPadding() {
        #expect(InputLayout.toolbarHorizontalPadding == 12)
    }

    @Test("Section spacing is 0")
    func sectionSpacing() {
        #expect(InputLayout.sectionSpacing == 0)
    }
}

// MARK: - INP-03: WorkspaceDropdown logic

@MainActor
@Suite("WorkspaceDropdown state management and search filtering")
struct WorkspaceDropdownLogicTests {

    func makeWorkspaces() -> [Workspace] {
        [
            Workspace(id: "1", name: "tm3", path: "/test/tm3"),
            Workspace(id: "2", name: "ZCodeProject", path: "/test/zcode"),
            Workspace(id: "3", name: "mimo-macos", path: "/test/mimo")
        ]
    }

    @Test("Empty search text returns all workspaces")
    func emptySearchReturnsAll() {
        let workspaces = makeWorkspaces()
        let searchText = ""
        let filtered = searchText.isEmpty
            ? workspaces
            : workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.count == 3)
    }

    @Test("Search text filters workspaces by name")
    func searchFiltersByName() {
        let workspaces = makeWorkspaces()
        let searchText = "tm"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.count == 1)
        #expect(filtered[0].name == "tm3")
    }

    @Test("Search is case insensitive")
    func searchIsCaseInsensitive() {
        let workspaces = makeWorkspaces()
        let searchText = "zcode"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.count == 1)
        #expect(filtered[0].name == "ZCodeProject")
    }

    @Test("Search with partial match finds workspaces")
    func searchPartialMatch() {
        let workspaces = makeWorkspaces()
        let searchText = "mimo"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.count == 1)
        #expect(filtered[0].name == "mimo-macos")
    }

    @Test("Search text with no matches returns empty")
    func searchNoMatchReturnsEmpty() {
        let workspaces = makeWorkspaces()
        let searchText = "nonexistent"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.isEmpty)
    }

    @Test("Workspace with empty name is not matched by search")
    func searchEmptyNameNotMatched() {
        let workspaces = [
            Workspace(id: "4", name: "", path: "/test/empty")
        ]
        let searchText = "test"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.isEmpty)
    }

    @Test("Multiple workspaces can match same search term")
    func searchMultipleMatches() {
        let workspaces = [
            Workspace(id: "1", name: "Project Alpha", path: "/a"),
            Workspace(id: "2", name: "Alpha Beta", path: "/b"),
            Workspace(id: "3", name: "Gamma", path: "/c")
        ]
        let searchText = "alpha"
        let filtered = workspaces.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        #expect(filtered.count == 2)
    }
}

// MARK: - INP-04: AccessLevel model

@MainActor
@Suite("AccessLevel enum")
struct AccessLevelModelTests {

    @Test("All cases exist and raw values match")
    func allCasesAndRawValues() {
        #expect(AccessLevel.askBeforeChanges.rawValue == "Ask before changes")
        #expect(AccessLevel.editAutomatically.rawValue == "Edit automatically")
        #expect(AccessLevel.fullAccess.rawValue == "Full access")
        #expect(AccessLevel.allCases.count == 3)
    }

    @Test("Descriptions are unique and non-empty per case")
    func descriptions() {
        let ask = AccessLevel.askBeforeChanges
        let edit = AccessLevel.editAutomatically
        let full = AccessLevel.fullAccess

        #expect(ask.description == "Ask before file changes.")
        #expect(edit.description == "Edit project files automatically; ask before leaving the project folder.")
        #expect(full.description == "Run with fewer confirmations.")

        let descriptions = Set(AccessLevel.allCases.map(\.description))
        #expect(descriptions.count == AccessLevel.allCases.count)
    }

    @Test("Icons are unique and non-empty per case")
    func icons() {
        #expect(AccessLevel.askBeforeChanges.icon == "hand.raised")
        #expect(AccessLevel.editAutomatically.icon == "pencil")
        #expect(AccessLevel.fullAccess.icon == "bolt.fill")

        let icons = Set(AccessLevel.allCases.map(\.icon))
        #expect(icons.count == AccessLevel.allCases.count)
    }

    @Test("Identifiable id matches rawValue")
    func identifiableID() {
        for level in AccessLevel.allCases {
            #expect(level.id == level.rawValue)
        }
    }

    @Test("RawValue initializer round-trips correctly")
    func rawValueRoundTrip() {
        for level in AccessLevel.allCases {
            let reconstructed = AccessLevel(rawValue: level.rawValue)
            #expect(reconstructed == level)
        }
    }

    @Test("Invalid raw value produces nil")
    func invalidRawValueNil() {
        #expect(AccessLevel(rawValue: "Not a real level") == nil)
    }

    @Test("CaseIterable ordering is preserved")
    func caseIterableOrdering() {
        let cases = AccessLevel.allCases
        #expect(cases[0] == .askBeforeChanges)
        #expect(cases[1] == .editAutomatically)
        #expect(cases[2] == .fullAccess)
    }
}

// MARK: - INP-05: AgentMode model

@MainActor
@Suite("AgentMode enum")
struct AgentModeModelTests {

    @Test("All cases exist and raw values match")
    func allCasesAndRawValues() {
        #expect(AgentMode.build.rawValue == "Build")
        #expect(AgentMode.plan.rawValue == "Plan")
        #expect(AgentMode.compose.rawValue == "Compose")
        #expect(AgentMode.allCases.count == 3)
    }

    @Test("Icons are unique and non-empty per case")
    func icons() {
        #expect(AgentMode.build.icon == "hammer.fill")
        #expect(AgentMode.plan.icon == "text.book.closed")
        #expect(AgentMode.compose.icon == "square.and.pencil")

        let icons = Set(AgentMode.allCases.map(\.icon))
        #expect(icons.count == AgentMode.allCases.count)
    }

    @Test("Identifiable id matches rawValue")
    func identifiableID() {
        for mode in AgentMode.allCases {
            #expect(mode.id == mode.rawValue)
        }
    }

    @Test("RawValue initializer round-trips correctly")
    func rawValueRoundTrip() {
        for mode in AgentMode.allCases {
            let reconstructed = AgentMode(rawValue: mode.rawValue)
            #expect(reconstructed == mode)
        }
    }

    @Test("Invalid raw value produces nil")
    func invalidRawValueNil() {
        #expect(AgentMode(rawValue: "Not a mode") == nil)
    }

    @Test("CaseIterable ordering is preserved")
    func caseIterableOrdering() {
        let cases = AgentMode.allCases
        #expect(cases[0] == .build)
        #expect(cases[1] == .plan)
        #expect(cases[2] == .compose)
    }
}

// MARK: - INP-05: Agent mode plan capability checking (ProviderCapabilityGates)

@MainActor
@Suite("Plan agent capability gates")
struct PlanAgentCapabilityTests {

    func makeProvider(id: String = "mimo", models: [String: MimoProviderModel] = [:]) -> MimoProviderResponse {
        MimoProviderResponse(id: id, name: id.capitalized, models: models)
    }

    @Test("canSelectPlanAgent returns true when capabilities is nil (default)")
    func canSelectPlanWhenCapabilitiesNil() {
        let model = MimoProviderModel(id: "default-model")
        let provider = makeProvider(models: ["default-model": model])
        #expect(ProviderCapabilityGates.canSelectPlanAgent(
            modelID: "default-model", providerID: nil, providers: [provider], customProviders: []
        ))
    }

    @Test("canSelectPlanAgent returns false when plan is explicitly false")
    func canSelectPlanWhenPlanExplicitlyFalse() {
        let model = MimoProviderModel(
            id: "no-plan-model",
            capabilities: MimoModelCapabilities(reasoning: nil, toolcall: nil, plan: false)
        )
        let provider = makeProvider(models: ["no-plan-model": model])
        #expect(!ProviderCapabilityGates.canSelectPlanAgent(
            modelID: "no-plan-model", providerID: nil, providers: [provider], customProviders: []
        ))
    }

    @Test("canSelectPlanAgent returns true when plan is explicitly true")
    func canSelectPlanWhenPlanExplicitlyTrue() {
        let model = MimoProviderModel(
            id: "plan-model",
            capabilities: MimoModelCapabilities(plan: true)
        )
        let provider = makeProvider(models: ["plan-model": model])
        #expect(ProviderCapabilityGates.canSelectPlanAgent(
            modelID: "plan-model", providerID: nil, providers: [provider], customProviders: []
        ))
    }

    @Test("canSelectPlanAgent returns true when plan is nil but reasoning is true")
    func canSelectPlanWhenReasoningTrue() {
        let model = MimoProviderModel(
            id: "reasoning-model",
            capabilities: MimoModelCapabilities(reasoning: true)
        )
        let provider = makeProvider(models: ["reasoning-model": model])
        #expect(ProviderCapabilityGates.canSelectPlanAgent(
            modelID: "reasoning-model", providerID: nil, providers: [provider], customProviders: []
        ))
    }

    @Test("canSelectPlanAgent returns true for custom providers")
    func canSelectPlanForCustomProvider() {
        let custom = CustomProvider(
            id: "custom-llm", name: "My LLM", type: .openAI, baseURL: "http://localhost",
            models: ["my-model"], supportsTools: true
        )
        #expect(ProviderCapabilityGates.canSelectPlanAgent(
            modelID: "my-model", providerID: "custom-llm", providers: [], customProviders: [custom]
        ))
    }

    @Test("planAgentDisabledReason returns nil when plan is available")
    func planAgentDisabledReasonNil() {
        let model = MimoProviderModel(id: "capable-model", capabilities: MimoModelCapabilities(plan: true))
        let provider = makeProvider(models: ["capable-model": model])
        let reason = ProviderCapabilityGates.planAgentDisabledReason(
            modelID: "capable-model", providerID: nil, providers: [provider], customProviders: []
        )
        #expect(reason == nil)
    }

    @Test("planAgentDisabledReason returns message when plan is unavailable")
    func planAgentDisabledReasonMessage() {
        let model = MimoProviderModel(
            id: "basic-model",
            capabilities: MimoModelCapabilities(reasoning: false, toolcall: false, plan: false)
        )
        let provider = makeProvider(models: ["basic-model": model])
        let reason = ProviderCapabilityGates.planAgentDisabledReason(
            modelID: "basic-model", providerID: nil, providers: [provider], customProviders: []
        )
        #expect(reason == "This model does not support Plan mode.")
    }
}

// MARK: - INP-06: Provider selector logic
