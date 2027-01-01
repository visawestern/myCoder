import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices

@Suite("Expected task owner and queue admission")
struct ExpectedTaskVisibleOwnerTests {
    private let root = "/synthetic/owned-project"
    private let chat = "original-chat"

    @Test("Only the exact selected persisted project and feed admit a worker")
    func exactProjectOwner() {
        let owner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: root, storedDirectory: root)
        let selected = ChatSession(id: chat, directory: root)
        let workspace = Workspace(id: root, name: "Owned", path: root)
        #expect(ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: chat, workspace: workspace, owner: owner))
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: "other-chat", workspace: workspace, owner: owner))
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat,
            selected: ChatSession(id: "other-chat", directory: root), feedSessionID: chat, workspace: workspace, owner: owner))
        let foreign = Workspace(id: "/synthetic/foreign", name: "Foreign", path: "/synthetic/foreign")
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: chat, workspace: foreign, owner: owner))
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: "other-chat", selected: selected,
            feedSessionID: chat, workspace: workspace, owner: owner))
        let alias = "/synthetic/café"
        let alternate = "/synthetic/cafe\u{0301}"
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat,
            selected: ChatSession(id: chat, directory: alias), feedSessionID: chat,
            workspace: Workspace(id: alternate, name: "Alias", path: alternate),
            owner: .init(sessionID: chat, storedProjectID: alias, storedDirectory: alias)))
    }

    @Test("Standalone owner must never borrow a selected real workspace")
    func exactStandaloneOwner() {
        let key = ChatSession.standaloneProjectKey
        let owner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: key, storedDirectory: key)
        let selected = ChatSession(id: chat, directory: key)
        #expect(ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: chat, workspace: nil, owner: owner))
        #expect(ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: chat, workspace: Workspace(id: key, name: "Chats", path: key), owner: owner))
        #expect(!ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: chat, selected: selected,
            feedSessionID: chat, workspace: Workspace(id: root, name: "Owned", path: root), owner: owner))
    }

    @Test("An ownership hold retains a directive for a visible retry",
          arguments: [ExpectedTask.Status.pending, .assessing, .interrupted, .deferred])
    func deferredOwnerCanResume(status: ExpectedTask.Status) {
        var task = ExpectedTask(sessionID: chat, text: "Compare the current design", status: status,
                                deferTrigger: .afterMainTurn)
        let originalID = task.id
        #expect(ExpectedTaskIntakeLogic.deferUntilVisibleOwner(&task))
        #expect(task.id == originalID && task.text == "Compare the current design")
        #expect(task.status == .deferred && task.deferTrigger == nil && task.finishedAt == nil)
        #expect(ExpectedTaskIntakeLogic.waitsForVisibleOwner(task))
        #expect(ExpectedTaskStatusLogic.transition(&task, to: .assessing))
        #expect(!ExpectedTaskIntakeLogic.waitsForVisibleOwner(task))
    }

    @Test("An ownership hold cannot resurrect a terminal task or interrupt a running worker",
          arguments: [ExpectedTask.Status.done, .failed, .cancelled, .runningParallel, .verifying, .queuedInline])
    func holdLeavesOtherStates(status: ExpectedTask.Status) {
        var task = ExpectedTask(sessionID: chat, text: "retain state", status: status)
        #expect(!ExpectedTaskIntakeLogic.deferUntilVisibleOwner(&task))
        #expect(task.status == status)
    }

    @Test("A partially restored visible selection cannot supply another chat's primary route")
    func exactSavedRoute() {
        let route = ExpectedTaskOwnerRoute(providerID: "provider-A", modelID: "model-A")
        let selected = ChatSession(id: chat, directory: root, modelID: "model-A", providerID: "provider-A")
        #expect(ExpectedTaskIntakeLogic.savedRouteMatches(route, selected: selected,
            providerID: "provider-A", modelID: "model-A"))
        #expect(!ExpectedTaskIntakeLogic.savedRouteMatches(route, selected: selected,
            providerID: "provider-B", modelID: "model-B"))
        #expect(!ExpectedTaskIntakeLogic.savedRouteMatches(route, selected: ChatSession(id: chat, directory: root),
            providerID: "provider-A", modelID: "model-A"))
        let alias = ExpectedTaskOwnerRoute(providerID: "café", modelID: "model-A")
        let wrong = ChatSession(id: chat, directory: root, modelID: "model-A", providerID: "cafe\u{0301}")
        #expect(!ExpectedTaskIntakeLogic.savedRouteMatches(alias, selected: wrong,
            providerID: "café", modelID: "model-A"))
    }

    @Test("Saved configuration ignores another chat's override; malformed or Unicode-alias overrides deny")
    func exactOwnedRouter() throws {
        let modelA = ModelAssignment(providerID: "A", modelID: "A-model")
        let modelB = ModelAssignment(providerID: "B", modelID: "B-model")
        let a = ModelRoutingConfiguration(mode: .perRole, assignments: [.research: modelA])
        let b = ModelRoutingConfiguration(mode: .perRole, assignments: [.research: modelB])
        let encoder = JSONEncoder()
        let aData = try encoder.encode(a)
        let bData = try encoder.encode(b)
        let normalized = ChatSession.normalizedPath(root)
        #expect(ModelRoutingStore.resolveOwnedConfiguration(chats: [chat: aData, "foreign": bData],
            projects: [normalized: bData], projectRoot: root, sessionID: chat) == a)
        #expect(ModelRoutingStore.resolveOwnedConfiguration(chats: ["foreign": bData],
            projects: [normalized: aData], projectRoot: root, sessionID: chat) == a)
        #expect(ModelRoutingStore.resolveOwnedConfiguration(chats: [chat: Data([0])],
            projects: [normalized: aData], projectRoot: root, sessionID: chat) == nil)
        #expect(ModelRoutingStore.resolveOwnedConfiguration(chats: ["café": bData],
            projects: [normalized: aData], projectRoot: root, sessionID: "cafe\u{0301}") == nil)
        #expect(ModelRoutingStore.resolveOwnedConfiguration(chats: ["foreign": bData],
            projects: [:], projectRoot: "", sessionID: chat) == ModelRoutingConfiguration())
    }

    @MainActor
    @Test("An old assessment cannot release or overlap its replacement, including deferred publication")
    func exactAssessmentClaim() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: chat, text: "Examine design")
        store.add(task)
        #expect(store.ownsDatabase(bridge))
        #expect(!store.ownsDatabase(DatabaseBridge(db: DatabaseManager.createInMemory())))
        let first = try #require(store.claimAssessment(task))
        #expect(store.ownsAssessment(task.id, claim: first))
        store.update(id: task.id, sessionID: chat) { stored in
            _ = ExpectedTaskStatusLogic.transition(&stored, to: .deferred)
        }
        #expect(store.claimAssessment(task) == nil)
        store.finishAssessment(task.id, claim: first)
        let second = try #require(store.claimAssessment(task))
        #expect(second != first)
        store.finishAssessment(task.id, claim: first)
        #expect(store.ownsAssessment(task.id, claim: second))
        store.cancel(id: task.id, sessionID: chat)
        store.finishAssessment(task.id, claim: second)
        #expect(store.claimAssessment(task) == nil)
        #expect(store.tasks(for: chat).first?.status == .cancelled)
    }

}
