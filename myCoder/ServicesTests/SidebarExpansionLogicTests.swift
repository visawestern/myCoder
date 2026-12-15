import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("SID-06: workspace selection expansion")
struct SidebarExpansionLogicTests {
    @Test("selecting another workspace expands its section")
    func selectingAnotherWorkspaceExpands() {
        #expect(SidebarExpansionLogic.nextState(isAlreadySelected: false, isExpanded: false))
        #expect(SidebarExpansionLogic.nextState(isAlreadySelected: false, isExpanded: true))
    }

    @Test("clicking the current workspace toggles its section")
    func currentWorkspaceToggles() {
        #expect(SidebarExpansionLogic.nextState(isAlreadySelected: true, isExpanded: false))
        #expect(!SidebarExpansionLogic.nextState(isAlreadySelected: true, isExpanded: true))
    }

    @Test("Выбор проекта раскрывает его, но не схлопывает остальные")
    func selectionChangeState() {
        // Новый проект раскрывается, даже если был свёрнут.
        #expect(SidebarExpansionLogic.stateAfterSelection(
            workspaceID: "b", selectedID: "b", isExpanded: false))
        // Раскрытый ранее проект остаётся раскрытым.
        #expect(SidebarExpansionLogic.stateAfterSelection(
            workspaceID: "a", selectedID: "b", isExpanded: true))
        // Свёрнутый ранее проект не раскрывается принудительно.
        #expect(!SidebarExpansionLogic.stateAfterSelection(
            workspaceID: "a", selectedID: "b", isExpanded: false))
    }

    @Test("Раскрытие субагент-чатов переживает перезапуск")
    func chatExpansionStoreRoundTrip() {
        let suite = "SidebarExpansionLogicTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SidebarChatExpansionStore.load(defaults: defaults).isEmpty)
        SidebarChatExpansionStore.save(["s1", "s2"], defaults: defaults)
        #expect(SidebarChatExpansionStore.load(defaults: defaults) == ["s1", "s2"])
        // Chat ids live in their own namespace, never colliding with projects.
        #expect(SidebarChatExpansionStore.chatKey("x") != SidebarPinID.project("x"))
    }
}
