import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices

@Suite("One-shot bounded opening of a large local chat")
struct PassiveBoundedLazyOpeningTests {
    @Test("Only a complete ten-turn boundary in the same database epoch can precede the first body")
    func initialRowsAndStaleReceipts() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        let root = try OwnedPassiveFixtureDirectory.absentChild(UUID().uuidString)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = UUID().uuidString
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for n in 0..<300 {
            try db.insertMessage(id: "row-\(n)", sessionId: session, role: n.isMultiple(of: 2) ? "user" : "assistant",
                                 content: "Line \(n)", isFinished: true)
        }
        let scope = PassiveFreshOpeningIntent.Scope(
            owner: .init(windowID: UUID(), chatID: session, displayGeneration: UUID()),
            projectRoot: root.path, hydrationVisitID: UUID(), openingID: UUID())
        let revision = UUID()
        let ready = PassiveFreshOpeningIntent.Conditions(isLocal: true, hasCachedOrMergedRows: false,
            hasPublishedNonemptyBody: false, hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
        let epoch = try #require(db.navigatorMetadataReadEpoch())
        let request = PassiveLocalOpeningReadRequest(sessionID: session, openingID: scope.openingID,
                                                      hydrationVisitID: scope.hydrationVisitID)
        func read(_ count: Int, limit: Int = 60) -> PassiveLocalOpeningReadResult {
            .init(request: request, read: bridge.loadPassiveOpeningTail(sessionId: session, take: limit),
                  totalMessageCount: count, storageEpoch: epoch)
        }
        func consume(_ result: PassiveLocalOpeningReadResult, protected: Set<String> = []) throws
            -> PassiveFreshOpeningIntent.Proof? {
            var intent = PassiveFreshOpeningIntent()
            let began = intent.begin(scope: scope, previousVisitID: UUID(), conditions: ready)
            let completed = intent.complete(scope: scope, sourceRevision: revision)
            try #require(began && completed)
            let raw = result.read.messages
            let canonical = ChatFeedRenderLogic.snapshot(from: raw)
            let proof = intent.consumeLazy(scope: scope, sourceRevision: revision, conditions: ready,
                databaseGeneration: db.startupReadReceipt, result: result, currentEpoch: db.navigatorMetadataReadEpoch(),
                raw: raw, canonical: canonical, protectedRawIDs: protected)
            let replay = intent.consumeLazy(scope: scope, sourceRevision: revision, conditions: ready,
                databaseGeneration: db.startupReadReceipt, result: result, currentEpoch: epoch,
                raw: raw, canonical: canonical, protectedRawIDs: [])
            #expect(replay == nil)
            return proof
        }

        let exact = read(300)
        let proof = try #require(try consume(exact))
        #expect(proof.coverage.hiddenRawIDs == (240..<280).map { "row-\($0)" })
        #expect(proof.coverage.latestUserAnchors.count == 10)
        #expect(try consume(exact, protected: ["row-249"]) == nil)
        #expect(try consume(read(300, limit: 58)) == nil)
        #expect(try consume(read(250)) == nil)
        try db.insertMessage(id: "row-300", sessionId: session, role: "user", content: "New", isFinished: true)
        #expect(try consume(exact) == nil)
        #expect(!read(301).isBoundedLazyOpening)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @MainActor
    @Test("A cached visit keeps its own message dates and rejects a changed database or a stale visit")
    func cachedTailMustMatchPersistedRows() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        let root = try OwnedPassiveFixtureDirectory.absentChild(UUID().uuidString)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = UUID().uuidString
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for n in 0..<300 {
            try db.insertMessage(id: "row-\(n)", sessionId: session, role: n.isMultiple(of: 2) ? "user" : "assistant",
                                 content: "Line \(n)", isFinished: true)
        }
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        store.loadFromDatabase(sessionId: session, limit: 60)
        let dates = store.messages.map(\.timestamp)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
        let revision = UUID()
        let original = store.partsHydrationVisitID
        store.currentSessionID = nil
        store.currentSessionID = session
        let result = try #require(store.readReturningTail(sessionID: session))
        func admission(_ visit: UUID, interacting: Bool = false) -> PassiveFreshOpeningIntent.Proof? {
            store.verifiedReturningTail(result, scope: .init(owner: owner, projectRoot: root.path, hydrationVisitID: visit,
                openingID: result.request.openingID), revision: revision, conditions: .init(isLocal: true, hasCachedOrMergedRows: true,
                hasPublishedNonemptyBody: false, hasInteraction: interacting, hasFocusOrSeek: false,
                hasLiveOrUnsavedRows: false), bridge: bridge)
        }
        let visit = store.partsHydrationVisitID
        #expect(visit != original && admission(original) == nil)
        #expect(admission(visit, interacting: true) == nil)
        let proof = try #require(admission(visit))
        #expect(proof.coverage.hiddenRawIDs == (240..<280).map { "row-\($0)" })
        try db.insertMessage(id: "row-300", sessionId: session, role: "user", content: "Next", isFinished: true)
        #expect(admission(visit) == nil)
        #expect(store.messages.map(\.timestamp) == dates)
        #expect(store.messages.last?.id == "row-299")
    }
}
