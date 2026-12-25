import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// The fresh proof may remove only an already present canonical prefix.
/// Fixed-tail loading itself is deliberately unchanged.
@Suite("Fresh opening canonical fallback")
struct PassiveFreshOpeningFallbackTests {
    private struct FixtureCase {
        let roles: [String]
        let expectsWitness: Bool
    }

    @Test("Exact ten, shorter, an 80-row response, and unknown roles cannot hide extra rows")
    func unchangedCanonicalFallback() throws {
        let paired = Array(repeating: ["user", "assistant"], count: 10).flatMap { $0 }
        var unknown = Array(repeating: ["user", "assistant"], count: 12).flatMap { $0 }
        unknown[1] = "unknown-fixture-role"
        let cases: [FixtureCase] = [
            .init(roles: Array(paired.prefix(11)), expectsWitness: true),
            .init(roles: paired, expectsWitness: true),
            .init(roles: ["user"] + Array(repeating: "assistant", count: 80), expectsWitness: true),
            .init(roles: unknown, expectsWitness: false)
        ]
        for fixture in cases { try verifyCanonicalFallback(fixture) }
    }

    private func verifyCanonicalFallback(_ fixture: FixtureCase) throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-fallback-\(UUID())")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = UUID().uuidString
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for (index, role) in fixture.roles.enumerated() {
            try db.insertMessage(id: "row-\(index)", sessionId: session, role: role,
                                 content: "Fixture text \(index)", isFinished: index.isMultiple(of: 2))
        }
        let expected = fixture.roles.indices.suffix(60).map { "row-\($0)" }
        let ordinary = bridge.loadMessageTail(sessionId: session, take: 60)
        let read = bridge.loadPassiveOpeningTail(sessionId: session, take: 60)
        #expect(ordinary.map(\.id) == expected)
        #expect(read.messages.map(\.id) == expected)
        #expect(read.messages.map(\.role) == ordinary.map(\.role))
        #expect(read.messages.map(\.content) == ordinary.map(\.content))
        #expect(read.messages.map(\.isFinished) == ordinary.map(\.isFinished))
        #expect((read.witness != nil) == fixture.expectsWitness)

        let canonical = ChatFeedRenderLogic.snapshot(from: read.messages)
        let baseline = ChatFeedRenderLogic.snapshot(from: ordinary)
        let scope = PassiveFreshOpeningIntent.Scope(
            owner: .init(windowID: UUID(), chatID: session, displayGeneration: UUID()),
            projectRoot: root.path, hydrationVisitID: UUID(), openingID: UUID()
        )
        let revision = UUID()
        let conditions = PassiveFreshOpeningIntent.Conditions(
            isLocal: true, hasCachedOrMergedRows: false, hasPublishedNonemptyBody: false,
            hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false
        )
        var intent = PassiveFreshOpeningIntent()
        let begun = intent.begin(scope: scope, previousVisitID: nil, conditions: conditions)
        try #require(begun)
        let completed = intent.complete(scope: scope, sourceRevision: revision)
        try #require(completed)
        let proof = intent.consume(
            scope: scope, sourceRevision: revision, conditions: conditions, eager: true,
            databaseGeneration: db.startupReadReceipt, read: read, raw: read.messages,
            canonical: canonical, protectedRawIDs: []
        )
        #expect(proof == nil)
        #expect(canonical.messages.map(\.id) == baseline.messages.map(\.id))
        #expect(canonical.messages.map(\.content) == baseline.messages.map(\.content))

        // For a chain longer than the initial 60-row window, the full
        // stored history must still exist. This is NOT a claim of full-chain
        // initial rendering -- the leading user and first 20 replies are absent.
        let stored = try db.getMessagesBySession(sessionId: session, limit: nil, offset: 0)
        #expect(stored.map(\.id) == fixture.roles.indices.map { "row-\($0)" })
        if fixture.roles.count == 81 {
            #expect(ordinary.first?.id == "row-21" && ordinary.first?.role == .assistant)
            let spanRead = try db.readLocalDisplayHistorySpan(sessionID: session, userAnchorCount: 10)
            let span = try #require(spanRead)
            #expect(span.rows.map(\.position.id) == stored.map(\.id))
            #expect(span.userAnchors.map(\.id) == ["row-0"])
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
