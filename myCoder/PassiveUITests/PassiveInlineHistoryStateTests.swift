import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// Real local SQLite and the actual scene-bound passive source, without a
/// MessageStore, ordinary application window, provider or action path.
@MainActor
@Suite("Inline passive adjacent history ownership", .serialized, .timeLimit(.minutes(1)))
struct PassiveInlineHistoryStateTests {
    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let holder: WorkspacePassiveVisualHistoryPresentation
        let requestA: PassiveInlineHistoryRequest
        let requestB: PassiveInlineHistoryRequest
        let expectedA: [String]
    }

    @Test("Metadata-only preparation issues one bounded staged adjacent page and never mutates the browser selection")
    func oneReadOnlyAdjacentStage() async throws {
        let fixture = try makeFixture()
        let state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: { true })
        try #require(state.phase == .ready)
        #expect(state.intervalRowCount == 106 && state.missingRowCount == 46)
        #expect(state.stagedRows.isEmpty && state.stagedPageID == nil)
        #expect(fixture.holder.selection == nil)
        let permit = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        #expect(state.readPermit(fixture.requestA, isCurrent: { true }) == permit)

        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: { true })
        try #require(state.phase == .staged)
        let pageID = try #require(state.stagedPageID)
        let ids = state.stagedRows.map(\.messageID)
        #expect(ids == Array(fixture.expectedA[6..<46]))
        #expect(state.stagedRows.map(\.index) == Array(6..<46))
        #expect(state.stagedRows.count == 40 && state.missingRowCount == 46)
        #expect((ids + fixture.requestA.capture.rawKeys.map(\.id)) == Array(fixture.expectedA.dropFirst(6)))
        #expect(state.stagedRows.contains { $0.messageID == "a-u8-a1" && $0.visibleText == "Synthetic failure" })
        #expect(state.stagedRows.contains { $0.messageID == "a-u9-a1" && $0.needsMaterialization })
        #expect(ids.contains("a-u10") && !ids.contains(where: { $0.hasPrefix("a-u10-a") }))
        // The permit is spent at admission, not when a view finally appears.
        #expect(state.readPermit(fixture.requestA, isCurrent: { true }) == nil)
        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: {
            Issue.record("Spent permit must not invoke a current-owner check")
            return true
        })
        await state.prepare(fixture.requestA, isCurrent: { true })
        #expect(state.stagedPageID == pageID && state.stagedRows.map(\.messageID) == ids)
        #expect(fixture.holder.selection == nil)
        try expectUnchanged(fixture)
        state.cancel()
        #expect(state.phase == .idle && state.stagedRows.isEmpty && state.stagedPageID == nil)
    }

    @Test("A→B→A exact request round trip and foreign source cannot reuse or revoke the newer adjacent permit")
    func staleVisitAndForeignSource() async throws {
        let fixture = try makeFixture()
        let state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: { true })
        let old = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))

        await state.prepare(fixture.requestB, isCurrent: { true })
        #expect(state.phase == .complete && state.intervalRowCount == 4 && state.missingRowCount == 0)
        #expect(state.stagedRows.isEmpty && state.readPermit(fixture.requestB, isCurrent: { true }) == nil)
        // The actual request value is exactly the old A again; only the visit changes.
        await state.prepare(fixture.requestA, isCurrent: { true })
        let current = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        #expect(old != current)
        await state.readAdjacent(old, request: fixture.requestA, isCurrent: {
            Issue.record("Retired visit must not reach read admission")
            return true
        })
        #expect(state.phase == .ready && state.stagedRows.isEmpty)

        let capture = fixture.requestA.capture
        let foreign = PassiveVisualHistorySource(sceneID: capture.scope.owner.windowID, bridge: fixture.bridge)
        let foreignRequest = PassiveInlineHistoryRequest(holder: fixture.holder, capture: .init(
            source: foreign, scope: capture.scope, bridge: fixture.bridge, rawKeys: capture.rawKeys,
            windowStart: capture.windowStart, nativeStamp: capture.nativeStamp))
        // A new source object is not the existing scene's binding, even with
        // the same bridge and byte-exact scope. It cannot revoke the current visit.
        await state.prepare(foreignRequest, isCurrent: {
            Issue.record("Unbound source must not ask for current-owner permission")
            return true
        })
        #expect(state.phase == .ready && state.readPermit(fixture.requestA, isCurrent: { true }) == current)
        await state.readAdjacent(current, request: foreignRequest, isCurrent: {
            Issue.record("Foreign source cannot present another source's permit")
            return true
        })
        #expect(state.phase == .ready)
        await state.readAdjacent(current, request: fixture.requestA, isCurrent: { true })
        #expect(state.phase == .staged && state.stagedRows.count == 40)
        #expect(fixture.holder.selection == nil)
        try expectUnchanged(fixture)
    }

    @Test("A write between actual detached adjacent read and delivery rejects staged content")
    func changedEpochRejectsDelivery() async throws {
        let fixture = try makeFixture()
        let state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: { true })
        let permit = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        var checks = 0
        var wrote = false
        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: {
            checks += 1
            if checks == 2 {
                // Actual detached read has completed. Only this private fixture
                // receives an unrelated saved write before main-actor delivery.
                do {
                    let sql = try #require(fixture.database.db)
                    try sql.execute("PRAGMA query_only = OFF")
                    try fixture.database.insertSession(id: "unrelated", projectId: "fixture", title: "Unrelated",
                                                       directory: fixture.requestA.capture.scope.projectRoot)
                    try fixture.database.insertMessage(id: "unrelated-row", sessionId: "unrelated",
                                                       role: "user", content: "Synthetic external write")
                    try sql.execute("PRAGMA query_only = ON")
                    wrote = true
                } catch { Issue.record("Synthetic write failed: \(error)") }
            }
            return true
        })
        #expect(wrote && checks == 2)
        #expect(state.phase == .unavailable && state.stagedRows.isEmpty && state.stagedPageID == nil)
        #expect(state.readPermit(fixture.requestA, isCurrent: { true }) == nil)
        // No implicit retry from the same expired visit.
        await state.prepare(fixture.requestA, isCurrent: { true })
        #expect(state.phase == .unavailable)
        state.cancel()
        await state.prepare(fixture.requestA, isCurrent: { true })
        let fresh = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        await state.readAdjacent(fresh, request: fixture.requestA, isCurrent: { true })
        #expect(state.phase == .staged && state.stagedRows.count == 40)
        try expectUnchanged(fixture)
    }

    @Test("Late cancellation and an incorrect resident suffix cannot publish or authorize any inline rows")
    func cancellationAndWrongTail() async throws {
        let fixture = try makeFixture()
        let state = PassiveInlineHistoryState()
        let capture = fixture.requestA.capture
        var keys = capture.rawKeys
        keys[keys.count / 2] = .init(id: "invented-middle-row", role: keys[keys.count / 2].role)
        let wrong = PassiveInlineHistoryRequest(holder: fixture.holder, capture: .init(source: capture.source,
            scope: capture.scope, bridge: fixture.bridge, rawKeys: keys, windowStart: capture.windowStart,
            nativeStamp: capture.nativeStamp))
        await state.prepare(wrong, isCurrent: { true })
        #expect(state.phase == .unavailable && state.stagedRows.isEmpty)
        #expect(state.readPermit(wrong, isCurrent: { true }) == nil)

        await state.prepare(fixture.requestA, isCurrent: { true })
        let permit = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        var checks = 0
        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: {
            checks += 1
            if checks == 2 { state.cancel() }
            return true
        })
        #expect(checks == 2 && state.phase == .idle && state.stagedRows.isEmpty && state.stagedPageID == nil)
        await state.prepare(fixture.requestA, isCurrent: { true })
        let replacement = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        #expect(replacement != permit)
        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: {
            Issue.record("Cancelled permit cannot reach replacement's owner")
            return true
        })
        #expect(state.phase == .ready && state.stagedRows.isEmpty)
        var ownerChecks = 0
        await state.readAdjacent(replacement, request: fixture.requestA, isCurrent: {
            ownerChecks += 1
            return ownerChecks == 1
        })
        #expect(ownerChecks == 2 && state.phase == .unavailable && state.stagedRows.isEmpty)
        try expectUnchanged(fixture)
    }

    @Test("Initial admission cannot resurrect a callback-cancelled visit; final staged transfer is exact and one-use")
    func admissionCancellationAndStagedTransfer() async throws {
        let fixture = try makeFixture(), state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: {
            state.cancel()
            return true
        })
        #expect(state.phase == .idle && state.intervalRowCount == nil)
        await state.prepare(fixture.requestA, isCurrent: { true })
        let firstPermit = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        await state.readAdjacent(firstPermit, request: fixture.requestA, isCurrent: { true })
        let firstPageID = try #require(state.stagedPageID)
        await state.prepare(fixture.requestB, isCurrent: { true })
        await state.prepare(fixture.requestA, isCurrent: { true })
        let next = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        await state.readAdjacent(next, request: fixture.requestA, isCurrent: { true })
        let pageID = try #require(state.stagedPageID)
        #expect(firstPageID != pageID)
        #expect(state.takeStagedPage(firstPageID, request: fixture.requestA, isCurrent: {
            Issue.record("Retired page attempted new native transfer")
            return true
        }) == nil)
        state.discard(firstPermit, request: fixture.requestA)
        #expect(state.stagedPageID == pageID)
        let page = try #require(state.takeStagedPage(pageID, request: fixture.requestA, isCurrent: { true }))
        #expect(page.id == pageID && page.scope == fixture.requestA.capture.scope)
        #expect(page.nativeStamp == fixture.requestA.capture.nativeStamp && page.rows.count == 40)
        #expect(state.phase == .transferred && state.stagedRows.isEmpty && state.stagedPageID == nil)
        #expect(state.takeStagedPage(pageID, request: fixture.requestA, isCurrent: { true }) == nil)
        #expect(state.isTransferredPageCurrent(pageID, request: fixture.requestA, isCurrent: { true }))
        state.discard(next, request: fixture.requestA)
        #expect(!state.isTransferredPageCurrent(pageID, request: fixture.requestA, isCurrent: { true }))
        try expectUnchanged(fixture)
    }

    @Test("A real DB write after staging prevents final transfer, without presenting stale rows")
    func stagedEpochRejectsTransfer() async throws {
        let fixture = try makeFixture(), state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: { true })
        let permit = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        await state.readAdjacent(permit, request: fixture.requestA, isCurrent: { true })
        let pageID = try #require(state.stagedPageID)
        let sql = try #require(fixture.database.db)
        try sql.execute("PRAGMA query_only = OFF")
        try fixture.database.insertSession(id: "unrelated", projectId: "fixture", title: "Unrelated",
                                           directory: fixture.requestA.capture.scope.projectRoot)
        try fixture.database.insertMessage(id: "unrelated-row", sessionId: "unrelated",
                                           role: "user", content: "Synthetic external write after staging")
        try sql.execute("PRAGMA query_only = ON")
        #expect(state.takeStagedPage(pageID, request: fixture.requestA, isCurrent: { true }) == nil)
        #expect(state.phase == .unavailable && state.stagedRows.isEmpty)
        #expect(!state.isTransferredPageCurrent(pageID, request: fixture.requestA, isCurrent: { true }))
        try expectUnchanged(fixture)
    }

    @Test("Latest-ten logical 106 is known before prose; exact issued older cursor transfers bounded 40 then 6 only")
    func contiguousContinuation() async throws {
        let fixture = try makeFixture(), state = PassiveInlineHistoryState()
        await state.prepare(fixture.requestA, isCurrent: { true })
        #expect(state.intervalRowCount == 106 && state.unreadPrefixCount == 46 && state.stagedRows.isEmpty)
        let adjacent = try #require(state.readPermit(fixture.requestA, isCurrent: { true }))
        await state.readAdjacent(adjacent, request: fixture.requestA, isCurrent: { true })
        let firstID = try #require(state.stagedPageID)
        let first = try #require(state.takeStagedPage(firstID, request: fixture.requestA, isCurrent: { true }))
        #expect(first.logicalRowCount == 106 && first.unreadPrefixCount == 6 && first.rows.count == 40)
        #expect(state.unreadPrefixCount == 6 && state.isPresentationCurrent(firstID, request: fixture.requestA))
        let abandoned = try #require(state.continuationPermit(pageID: firstID, request: fixture.requestA, isCurrent: { true }))
        state.discard(abandoned, request: fixture.requestA)
        #expect(state.isPresentationCurrent(firstID, request: fixture.requestA) && state.unreadPrefixCount == 6)
        let next = try #require(state.continuationPermit(pageID: firstID, request: fixture.requestA, isCurrent: { true }))
        #expect(next != abandoned)
        await state.readContinuation(abandoned, request: fixture.requestA, isCurrent: {
            Issue.record("Retired continuation reached a new exact frontier")
            return true
        })
        #expect(state.phase == .transferred && state.stagedRows.isEmpty)
        await state.readContinuation(next, request: fixture.requestA, isCurrent: { true })
        try #require(state.phase == .staged)
        #expect(state.isPresentationCurrent(firstID, request: fixture.requestA))
        state.discard(adjacent, request: fixture.requestA)
        #expect(state.phase == .staged && state.stagedRows.count == 6)
        let olderID = try #require(state.stagedPageID)
        let older = try #require(state.takeStagedPage(olderID, request: fixture.requestA, isCurrent: { true }))
        #expect(older.unreadPrefixCount == 0 && older.logicalRowCount == 106 && state.unreadPrefixCount == 0)
        #expect((older.rows + first.rows).map(\.index) == Array(0..<46))
        #expect((older.rows + first.rows).map(\.messageID) + fixture.requestA.capture.rawKeys.map(\.id) == fixture.expectedA)
        #expect(state.continuationPermit(pageID: firstID, request: fixture.requestA, isCurrent: { true }) == nil)
        #expect(state.continuationPermit(pageID: olderID, request: fixture.requestA, isCurrent: { true }) == nil)
        #expect(!state.isPresentationCurrent(firstID, request: fixture.requestA))
        #expect(state.isPresentationCurrent(olderID, request: fixture.requestA))
        state.leavePresentation(pageID: firstID, request: fixture.requestA)
        #expect(state.isPresentationCurrent(olderID, request: fixture.requestA))
        state.leavePresentation(pageID: olderID, request: fixture.requestA)
        #expect(state.phase == .idle && !state.isPresentationCurrent(olderID, request: fixture.requestA))
        try expectUnchanged(fixture)
    }

    @Test("Ordinary controls receive exact lite rows and a separate gesture can go before the latest ten")
    func wholeOrdinaryWindowWithExplicitPredecessors() async throws {
        let f = try makeFixture(), state = PassiveInlineHistoryState()
        let request = PassiveInlineHistoryRequest(holder: f.requestA.holder, capture: f.requestA.capture,
                                                  includePreviewText: false)
        let saved = try f.database.getMessagesBySession(sessionId: "a")
        let initial = request.capture.rawKeys
        await state.prepare(request, isCurrent: { true })
        #expect(state.intervalRowCount == 106 && state.stagedInterval == nil)
        var parent: UUID?
        var prefix: [Message] = []
        var visual: PassiveInlineHistoryPresentation?
        for (n, expected) in [40, 6, 10].enumerated() {
            if let parent {
                if n == 2 {
                    #expect(state.continuationPermit(pageID: parent, request: request, isCurrent: { true }) == nil)
                }
                let permit = try #require(state.continuationPermit(pageID: parent, request: request,
                    includingEarlier: n == 2, isCurrent: { true }))
                await state.readContinuation(permit, request: request, isCurrent: { true })
            } else {
                let permit = try #require(state.readPermit(request, isCurrent: { true }))
                await state.readAdjacent(permit, request: request, isCurrent: { true })
            }
            let interval = try #require(state.stagedInterval)
            let receipts = state.stagedRows.map(\.receipt)
            #expect(state.stagedRows.allSatisfy { $0.visibleTexts.isEmpty && !$0.canReadVisibleTextIndividually })
            let rows = try #require(try f.bridge.inlineHistoryMessages(interval: interval, receipts: receipts))
            #expect(rows.count == expected)
            #expect(rows.map(\.id) == state.stagedRows.map(\.messageID))
            #expect(try f.bridge.inlineHistoryMessages(interval: interval, receipts: Array(receipts.reversed())) == nil)
            let id = try #require(state.stagedPageID)
            let next = try #require(state.takeStagedPage(id, request: request, isCurrent: { true }))
            if let previous = visual { visual = previous.prepending(next) }
            else { visual = .initial(next) }
            parent = id
            prefix.insert(contentsOf: rows, at: 0)
            let combined = prefix.map(\.id) + initial.map(\.id)
            #expect(combined == saved.suffix(combined.count).map(\.id))
            #expect(visual?.rows.map(\.messageID) == prefix.map(\.id))
            #expect(state.intervalRowCount == 106 && request.capture.rawKeys == initial)
            if n == 1 { #expect(combined == f.expectedA) }
        }
        let last = try #require(parent)
        #expect(state.continuationPermit(pageID: last, request: request, includingEarlier: true, isCurrent: { true }) == nil)
        #expect(prefix.map(\.content) == saved.prefix(56).map(\.content))
        #expect(prefix.filter(\.wasInterrupted).map(\.id) == ["a-u9-a1"])
        state.leavePresentation(pageID: last, request: request)
        #expect(state.phase == .idle && state.stagedInterval == nil)
        try expectUnchanged(f)
    }

    private func expectUnchanged(_ fixture: Fixture) throws {
        let sql = try #require(fixture.database.db)
        let a = try fixture.database.getMessagesBySession(sessionId: "a")
        #expect(a.count == 116 && a.suffix(106).map(\.id) == fixture.expectedA)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(fixture.holder.selection == nil)
    }

    private func makeFixture() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inline-history-" + UUID().uuidString)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: "a", projectId: "fixture", title: "A", directory: root.path)
        try db.insertSession(id: "b", projectId: "fixture", title: "B", directory: root.path)
        try db.insertMessage(id: "earlier", sessionId: "a", role: "assistant", content: "Earlier unanchored saved row")
        var groups: [[String]] = []
        for index in 0..<13 {
            let user = "a-u\(index)"
            try db.insertMessage(id: user, sessionId: "a", role: "user", content: "Saved question \(index)")
            var ids = [user]
            let replies = index == 12 ? 80 : (index == 10 ? 0 : 2)
            for reply in 0..<replies {
                let id = "\(user)-a\(reply)"
                try db.insertMessage(id: id, sessionId: "a", role: "assistant",
                    content: index == 8 && reply == 1 ? "Synthetic failure" : "Saved answer \(reply)",
                    metadata: index == 9 && reply == 1 ? "{\"wasInterrupted\":true}" : nil,
                    isFinished: !(index == 12 && reply == 79))
                ids.append(id)
            }
            groups.append(ids)
        }
        for index in 0..<2 {
            try db.insertMessage(id: "b-u\(index)", sessionId: "b", role: "user", content: "Question")
            try db.insertMessage(id: "b-a\(index)", sessionId: "b", role: "assistant", content: "Answer")
        }
        try sql.execute("UPDATE messages SET created_at = rowid")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: UUID(), bridge: bridge)
        let a = try request(chat: "a", root: root.path, db: db, bridge: bridge, holder: holder)
        let b = try request(chat: "b", root: root.path, db: db, bridge: bridge, holder: holder)
        try sql.execute("PRAGMA query_only = ON")
        try #require(a.capture.rawKeys.count == 60 && a.capture.windowStart == 56)
        return .init(database: db, bridge: bridge, holder: holder, requestA: a, requestB: b,
                     expectedA: Array(groups.suffix(10).joined()))
    }

    private func request(chat: String, root: String, db: DatabaseManager, bridge: DatabaseBridge,
                         holder: WorkspacePassiveVisualHistoryPresentation) throws -> PassiveInlineHistoryRequest {
        let stored = try db.getMessageTail(sessionId: chat, take: 60)
        let rawIDs = stored.map(\.id), keys = stored.map { PassiveVisualHistoryResidentKey(id: $0.id, role: $0.role) }
        let total = bridge.messageCount(sessionId: chat)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: holder.ownerID, chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root, sessionDirectory: root,
                                              hydrationVisitID: UUID(), sourceRevision: UUID())
        let source = try #require(holder.source(sceneID: owner.windowID, bridge: bridge))
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let local = PassiveLazyPrependRuntime.Scope(owner: owner, projectRoot: root,
                                                    hydrationVisitID: scope.hydrationVisitID)
        let publication = try #require(runtime.stageBody(scope: local, sourceRevision: scope.sourceRevision,
            rawIDs: rawIDs, displayedIDs: rawIDs, ledger: ledger))
        return .init(holder: holder, capture: .init(source: source, scope: scope, bridge: bridge,
            rawKeys: keys, windowStart: total - keys.count, nativeStamp: publication.stamp))
    }
}
