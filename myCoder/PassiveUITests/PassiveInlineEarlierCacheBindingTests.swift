import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// Actual prepared private in-memory SQLite connection and metadata state.
/// No native window, user database, cache purge, or active/provider operation.
@MainActor
@Suite("Inline earlier cache original source binding", .serialized, .timeLimit(.minutes(1)))
struct PassiveInlineEarlierCacheBindingTests {
    @Test("Same IDs and native stamp cannot revive another source, prepared generation or metadata visit")
    func exactSourceAndVisit() async throws {
        let db = DatabaseManager.createInMemory()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inline-cache-binding-" + UUID().uuidString)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: "chat", projectId: "fixture", title: "Chat", directory: root.path)
        try db.insertMessage(id: "question", sessionId: "chat", role: "user", content: "Synthetic question")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: UUID(), bridge: bridge)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: holder.ownerID, chatID: "chat", displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        let source = try #require(holder.source(sceneID: owner.windowID, bridge: bridge))
        let stamp = PassiveLazyPrependStamp(owner: owner, projectRoot: root.path,
            hydrationVisitID: scope.hydrationVisitID, sourceRevision: scope.sourceRevision, revision: UUID())
        func request(source: PassiveVisualHistorySource, bridge: DatabaseBridge,
                     includePreviewText: Bool = false) -> PassiveInlineHistoryRequest {
            .init(holder: holder, capture: .init(source: source, scope: scope, bridge: bridge,
                rawKeys: [.init(id: "question", role: "user")], windowStart: 0, nativeStamp: stamp),
                includePreviewText: includePreviewText)
        }
        let original = request(source: source, bridge: bridge)
        let backend = PassiveInlineEarlierCacheRuntime.Backend(
            scope: .init(projectID: "fixture", projectPath: root.path, chatID: "chat", chatDirectory: root.path),
            visit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1))
        let state = PassiveInlineHistoryState()
        await state.prepare(original, isCurrent: { true })
        try #require(state.phase == .complete && state.intervalRowCount == 1)
        let visit = state.cacheOwnershipVisitID
        let generation = try #require(db.startupReadReceipt)
        let binding = try #require(PassiveInlineEarlierCacheRuntime.Binding(
            request: original, backend: backend, stateVisit: visit))
        #expect(binding.matches(original, backend: backend, stateVisit: visit))

        let foreignSource = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        #expect(!binding.matches(request(source: foreignSource, bridge: bridge), backend: backend, stateVisit: visit))
        let foreignBridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        #expect(!binding.matches(request(source: source, bridge: foreignBridge), backend: backend, stateVisit: visit))
        #expect(!binding.matches(request(source: source, bridge: bridge, includePreviewText: true),
                                 backend: backend, stateVisit: visit))
        let roundTrip = PassiveInlineEarlierCacheRuntime.Backend(scope: backend.scope,
            visit: .init(projectOwnershipEpoch: backend.visit.projectOwnershipEpoch, chatOwnershipEpoch: 3))
        #expect(!binding.matches(original, backend: roundTrip, stateVisit: visit))

        // No source changes, but the metadata visit has genuinely been retired.
        state.cancel()
        #expect(state.cacheOwnershipVisitID != visit)
        #expect(!binding.matches(original, backend: backend, stateVisit: state.cacheOwnershipVisitID))
        // Only this owned in-memory fixture is disconnected/reopened.
        db.disconnectForReset()
        #expect(db.startupReadReceipt == nil && !binding.matches(original, backend: backend, stateVisit: visit))
        db.reopenAfterReset()
        let fresh = try #require(db.startupReadReceipt)
        #expect(fresh != generation)
        #expect(!binding.matches(original, backend: backend, stateVisit: visit))
    }
}
