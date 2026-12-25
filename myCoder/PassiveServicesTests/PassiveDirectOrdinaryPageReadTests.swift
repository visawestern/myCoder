import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Exact direct-ID ordinary local predecessor reads")
struct PassiveDirectOrdinaryPageReadTests {
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let source: PassiveVisualHistorySource
        let scope: PassiveVisualHistoryScope
        let opening: PassiveVisualHistorySource.Opening
        let receipt: PassiveVisualHistoryOrdinaryNavigationReceipt
        let total: Int
        var chat: String { scope.owner.chatID }
        var richID: String { "m\(total - 100)" }
    }

    /// - Input: synthetic source size and optional malformed persisted fixture edit before proof.
    /// - Output: actual prepared owner/epoch, resident raw tail and issued exact predecessor.
    /// - What: all timestamps tie deliberately; rowid order and normal stored
    ///   metadata/lite parts must remain identical. No active MessageStore or provider.
    /// - Dependencies: real in-memory SQLite, actual passive navigation source.
    private func fixture(total: Int = 160, mutate: ((Connection, String) throws -> Void)? = nil,
                         queryOnly: Bool = true) throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ordinary-direct-id-\(UUID().uuidString)", isDirectory: true)
        let chat = "direct-chat"
        let richID = "m\(total - 100)"
        try db.insertProject(id: "project", name: "Synthetic", path: root.path)
        try db.insertSession(id: chat, projectId: "project", title: "Saved", directory: root.path)
        try db.insertSession(id: "foreign-chat", projectId: "project", title: "Foreign", directory: root.path)
        try db.insertMessage(id: "foreign-row", sessionId: "foreign-chat", role: "user", content: "Other saved chat")
        let send = MessageSendInfo(modelID: "synthetic-model", providerID: "synthetic-provider",
            temperature: 0.3, maxTokens: 123, tools: ["synthetic-tool"], sentAt: Date(timeIntervalSince1970: 100))
        let metadata = MessageMetadataCodec.encode(sendInfo: send, contextSummary: "Synthetic saved summary", wasInterrupted: true)
        try db.inTransaction {
            for index in 0..<total {
                let user = index == total - 101 || (index < total - 101 && index.isMultiple(of: 2))
                let rich = "m\(index)" == richID
                try db.insertMessage(id: "m\(index)", sessionId: chat, role: user ? "user" : "assistant",
                    content: "Synthetic saved row \(index)", modelId: rich ? "synthetic-model" : nil,
                    providerId: rich ? "synthetic-provider" : nil, reasoning: rich ? "Saved reasoning" : nil,
                    metadata: rich ? metadata : nil, isFinished: !rich)
            }
        }
        try sql.execute("UPDATE messages SET created_at = 123456")
        try sql.run("UPDATE messages SET prompt_tokens = 11, completion_tokens = 7, cost_usd = 0.25 WHERE id = ?", richID)
        try seedParts(db, id: richID)
        try mutate?(sql, richID)
        if queryOnly { try sql.execute("PRAGMA query_only = ON") }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        let source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        let opened = try source.open(scope: scope)
        let opening = try #require(opened)
        let resident = bridge.loadMessageTail(sessionId: chat, take: 60)
        try #require(resident.count == 60)
        let prepared = try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(resident), residentWindowStart: total - 60)
        let plan = try #require(prepared)
        guard case let .preceding(receipt) = plan else { throw CocoaError(.coderInvalidValue) }
        try #require(receipt.rowCount == 40 && receipt.predecessorIDs == ((total - 100)..<(total - 60)).map { "m\($0)" })
        return .init(db: db, bridge: bridge, source: source, scope: scope, opening: opening, receipt: receipt, total: total)
    }

    private func seedParts(_ db: DatabaseManager, id: String) throws {
        try db.insertMessagePart(id: "part-text", messageId: id, type: "text", content: "Saved body part", sequenceOrder: 0)
        try db.insertMessagePart(id: "part-reason", messageId: id, type: "reasoning", content: "Hidden reasoning", sequenceOrder: 1)
        try db.insertMessagePart(id: "part-tool", messageId: id, type: "tool_call", toolName: "synthetic-tool",
            toolArgs: "{}", toolResult: "Stored result, not lite prose", toolCallId: "call-1", sequenceOrder: 2)
        try db.insertMessagePart(id: "part-image", messageId: id, type: "image", content: "image/png|AA==", sequenceOrder: 3)
        try db.insertMessagePart(id: "part-context", messageId: id, type: "compiled_context", content: "Hidden compiled context", sequenceOrder: 4)
        try db.insertMessagePart(id: "part-route", messageId: id, type: "route_info", content: "[\"local\",\"synthetic\"]", sequenceOrder: 5)
        try db.insertMessagePart(id: "part-note", messageId: id, type: "orchestrator_note", content: "Synthetic note", sequenceOrder: 6)
        try db.insertMessagePart(id: "part-begin", messageId: id, type: "step_start", sequenceOrder: 7)
        try db.insertMessagePart(id: "part-end", messageId: id, type: "step_finish", sequenceOrder: 8)
    }

    @Test("Issued IDs read the exact ordinary records and real lite parts in same-second order")
    func directRecordAndLiteParity() throws {
        let f = try fixture()
        let count = f.receipt.rowCount
        let offset = f.receipt.residentWindowStart - count
        let stockRecords = try f.db.getMessagesBySession(sessionId: f.chat, limit: count, offset: offset)
        let exactRecords = try f.db.withPassiveVisualSnapshot(generation: f.opening.interval.generation,
                                                             requiredStamp: f.opening.interval.readStamp) { connection, _ in
            try f.db.readPassiveOrdinaryPageRecords(connection: connection, interval: f.opening.interval, receipt: f.receipt)
        }
        let directRecords = try #require(exactRecords)
        try #require(directRecords.count == stockRecords.count && directRecords.count == count)
        #expect(directRecords.map(\.id) == f.receipt.predecessorIDs)
        #expect(zip(stockRecords, directRecords).allSatisfy { sameRecord($0.0, $0.1) })

        let stock = f.bridge.loadOlderPage(sessionId: f.chat, beforeIndex: f.receipt.residentWindowStart, pageSize: count)
        let direct = try #require(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: f.chat,
            interval: f.opening.interval, receipt: f.receipt))
        try #require(stock.messages.count == direct.messages.count && direct.messages.count == count)
        #expect(stock.hasMore == direct.hasMore)
        #expect(zip(stock.messages, direct.messages).allSatisfy { sameLite($0.0, $0.1) })
        let rich = try #require(direct.messages.first)
        #expect(rich.id == f.richID && !rich.isFinished && rich.wasInterrupted)
        #expect(rich.sendInfo?.modelID == "synthetic-model" && rich.contextSummary == "Synthetic saved summary")
        #expect(rich.litePartRecordIDs?.count == 9 && rich.toolResultMeta["call-1"]?.hasStoredResult == true)
        #expect(try f.source.isCurrent(opening: f.opening, currentScope: f.scope))
        try requirePrimaryKeyPlan(f)
    }

    enum Malformed: String, CaseIterable, Sendable { case requiredContent, optionalMetadata, partType }

    @Test("Malformed typed issued bodies or lite parts deny the strict read, not a synthetic page",
          arguments: Malformed.allCases)
    func rejectsMalformed(_ kind: Malformed) throws {
        let f = try fixture(mutate: { sql, richID in
            switch kind {
            case .requiredContent:
                try sql.run("UPDATE messages SET content = X'FF00' WHERE id = ?", richID)
            case .optionalMetadata:
                try sql.run("UPDATE messages SET metadata = X'FF00' WHERE id = ?", richID)
            case .partType:
                try sql.execute("UPDATE message_parts SET type = X'FF00' WHERE id = 'part-text'")
            }
        })
        // Actual original metadata-only source could issue the coordinates;
        // malformed payload is discovered only by this bounded strict read.
        #expect(f.receipt.rowCount == 40)
        #expect(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: f.chat,
            interval: f.opening.interval, receipt: f.receipt) == nil)
        #expect(try f.source.isCurrent(opening: f.opening, currentScope: f.scope))
    }

    @Test("Foreign owner/interval, byte-alias IDs and a stale stored owner/epoch cannot enter direct payload")
    func rejectsForeignAliasAndStale() throws {
        let f = try fixture(queryOnly: false)
        #expect(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: "foreign-chat",
            interval: f.opening.interval, receipt: f.receipt) == nil)
        let foreignScope = PassiveVisualHistoryScope(owner: .init(windowID: f.scope.owner.windowID,
            chatID: "foreign-chat", displayGeneration: UUID()), projectRoot: f.scope.projectRoot,
            sessionDirectory: f.scope.sessionDirectory, hydrationVisitID: UUID(), sourceRevision: UUID())
        let foreign = try f.source.open(scope: foreignScope)
        let other = try #require(foreign)
        #expect(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: "foreign-chat",
            interval: other.interval, receipt: f.receipt) == nil)
        #expect(f.db.passiveOrdinaryPageQuery(sessionID: f.chat, predecessorIDs: ["é", "e\u{0301}"]) == nil)
        let sql = try #require(f.db.db)
        try sql.run("UPDATE messages SET session_id = 'foreign-chat' WHERE id = ?", f.richID)
        #expect(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: f.chat,
            interval: f.opening.interval, receipt: f.receipt) == nil)
        #expect(!(try f.source.isCurrent(opening: f.opening, currentScope: f.scope)))
    }

    @Test("Actual persisted canonically equivalent ID spellings cannot issue a direct ordinary page")
    func rejectsPersistedAlias() throws {
        let f = try fixture(queryOnly: false)
        let sql = try #require(f.db.db)
        try sql.run("UPDATE messages SET id = ? WHERE id = ?", "é", f.receipt.predecessorIDs[1])
        try sql.run("UPDATE messages SET id = ? WHERE id = ?", "e\u{0301}", f.receipt.predecessorIDs[2])
        let fresh = try f.source.open(scope: f.scope)
        let opening = try #require(fresh)
        let resident = f.bridge.loadMessageTail(sessionId: f.chat, take: 60)
        let aliased = try f.source.prepareOrdinaryNavigation(opening: opening, currentScope: f.scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(resident), residentWindowStart: f.total - 60)
        #expect(aliased == nil)
        #expect(f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: f.chat,
            interval: f.opening.interval, receipt: f.receipt) == nil)
    }

    @Test("Repeated bounded local payload timing: indexed issued IDs versus ordinary offset",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_DIRECT_ID_PAGE"] == "1"),
          arguments: [4_000, 40_000])
    func indexedPayloadBenchmark(total: Int) throws {
        let f = try fixture(total: total)
        try requirePrimaryKeyPlan(f)
        var offsetSamples: [Double] = []
        var directSamples: [Double] = []
        for round in 1...7 {
            var before: [Message]?
            var after: [Message]?
            for direct in round.isMultiple(of: 2) ? [true, false] : [false, true] {
                let start = ContinuousClock.now
                if direct {
                    let page = f.bridge.loadPassiveOrdinaryPredecessorPage(sessionId: f.chat,
                        interval: f.opening.interval, receipt: f.receipt)
                    let elapsed = start.duration(to: .now)
                    let checked = try #require(page)
                    directSamples.append(milliseconds(elapsed))
                    after = checked.messages
                } else {
                    let page = f.bridge.loadOlderPage(sessionId: f.chat,
                        beforeIndex: f.receipt.residentWindowStart, pageSize: f.receipt.rowCount)
                    offsetSamples.append(milliseconds(start.duration(to: .now)))
                    before = page.messages
                }
            }
            let old = try #require(before)
            let new = try #require(after)
            try #require(old.count == f.receipt.rowCount && new.count == old.count)
            #expect(zip(old, new).allSatisfy { sameLite($0.0, $0.1) })
        }
        // Repeated warm in-memory payload reads only, not whole page prepare,
        // navigator, markdown, native layout or user click.
        print("P01 direct_id_payload rows=\(total) pairs=7 offset_median_ms=\(median(offsetSamples)) direct_median_ms=\(median(directSamples))")
    }

    private func requirePrimaryKeyPlan(_ f: Fixture) throws {
        let query = try #require(f.db.passiveOrdinaryPageQuery(sessionID: f.chat,
                                                              predecessorIDs: f.receipt.predecessorIDs))
        let sql = try #require(f.db.db)
        let expression = query.expression
        let rows = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + expression.template, expression.bindings))
        let details = rows.compactMap { $0[3] as? String }
        #expect(details.contains { $0.contains("SEARCH") && $0.contains("id=?") })
        #expect(!details.contains { $0.contains("SCAN messages") })
        print("P01 direct_id_plan rows=\(f.total) \(details.joined(separator: " | "))")
    }

    private func sameRecord(_ lhs: MessageRecord, _ rhs: MessageRecord) -> Bool {
        lhs.id == rhs.id && lhs.sessionId == rhs.sessionId && lhs.role == rhs.role
            && lhs.content == rhs.content && lhs.createdAt == rhs.createdAt && lhs.reasoning == rhs.reasoning
            && lhs.isFinished == rhs.isFinished && lhs.modelId == rhs.modelId && lhs.providerId == rhs.providerId
            && lhs.promptTokens == rhs.promptTokens && lhs.completionTokens == rhs.completionTokens
            && lhs.costUsd == rhs.costUsd && lhs.metadata == rhs.metadata
    }

    private func sameLite(_ lhs: Message, _ rhs: Message) -> Bool {
        // The preexisting lite decoder gives a fresh in-memory timestamp and
        // tool snapshot UUID on each read; compare presence, not these ephemeral values.
        lhs.id == rhs.id && lhs.role == rhs.role && lhs.content == rhs.content
            && lhs.reasoning == rhs.reasoning && lhs.reasoningSegments == rhs.reasoningSegments
            && lhs.isStreaming == rhs.isStreaming && lhs.isFinished == rhs.isFinished
            && lhs.wasInterrupted == rhs.wasInterrupted && lhs.sendInfo == rhs.sendInfo
            && lhs.contextSummary == rhs.contextSummary && lhs.litePartRecordIDs == rhs.litePartRecordIDs
            && (lhs.liteToolResultSnapshotID == nil) == (rhs.liteToolResultSnapshotID == nil)
            && lhs.toolResultMeta.keys.sorted() == rhs.toolResultMeta.keys.sorted()
            && lhs.toolResultMeta.allSatisfy { key, value in
                rhs.toolResultMeta[key].map {
                    $0.callID == value.callID && $0.hasStoredResult == value.hasStoredResult && $0.length == value.length
                } == true
            }
            && lhs.parts.count == rhs.parts.count && zip(lhs.parts, rhs.parts).allSatisfy { samePart($0.0, $0.1) }
            && MessageEditLogic.canEdit(lhs) == MessageEditLogic.canEdit(rhs)
            && MessageEditLogic.canResend(lhs) == MessageEditLogic.canResend(rhs)
    }

    private func samePart(_ lhs: MessagePartContent, _ rhs: MessagePartContent) -> Bool {
        switch (lhs, rhs) {
        case let (.text(a), .text(b)), let (.reasoning(a), .reasoning(b)),
             let (.compiledContext(a), .compiledContext(b)), let (.orchestratorNote(a), .orchestratorNote(b)):
            return a.utf8.elementsEqual(b.utf8)
        case let (.toolCall(a, b, c, d), .toolCall(e, f, g, h)): return a == e && b == f && c == g && d == h
        case let (.image(a, b), .image(c, d)): return a == c && b == d
        case let (.routeInfo(a), .routeInfo(b)): return a == b
        case (.stepStart, .stepStart), (.stepFinish, .stepFinish): return true
        default: return false
        }
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1_000_000_000_000_000
    }

    private func median(_ samples: [Double]) -> Double { samples.sorted()[samples.count / 2] }
}
