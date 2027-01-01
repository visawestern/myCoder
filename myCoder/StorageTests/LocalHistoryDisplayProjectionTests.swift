import Foundation
import MyCoderStorageTestSupport
import SQLite
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Large hidden payloads are test-owned data. No result is executed, expanded,
/// interpreted or exported; the only measured operation is a local read.
@Suite("Local history display projection")
struct LocalHistoryDisplayProjectionTests {
    @Test("The first local page skips unused content lengths and retains the exact display fields")
    func firstPageDoesNotMeasureHiddenContent() throws {
        let fixture = try Fixture(messageCount: 12)
        let db = fixture.database
        let ids = fixture.ids
        let legacy = try db.getMessagePartsLite(messageIds: ids)
        let display = try db.getMessagePartsForHistoryDisplay(messageIds: ids)
        let expectedIDs = Set(ids)
        #expect(Set(legacy.keys) == expectedIDs && Set(display.keys) == expectedIDs)
        for id in ids {
            let before = try #require(legacy[id])
            let after = try #require(display[id])
            try #require(before.count == after.count && before.count == 5)
            #expect(before[1].contentLength == fixture.hiddenScalarCount)
            #expect(before[2].contentLength == fixture.hiddenScalarCount)
            #expect(before[3].contentLength == fixture.imageScalarCount)
            for (old, new) in zip(before, after) {
                #expect(old.id == new.id && old.messageId == new.messageId && old.type == new.type)
                #expect(old.content == new.content && old.toolName == new.toolName && old.toolArgs == new.toolArgs)
                #expect(old.toolCallId == new.toolCallId && old.sequenceOrder == new.sequenceOrder)
                #expect(old.hasToolResult == new.hasToolResult && old.toolResultLength == new.toolResultLength)
            }
        }
        #expect(try db.getMessagePartsForHistoryDisplay(messageIds: []).isEmpty)

        let connection = try #require(db.db)
        let trace = Mutex<[String]>([])
        connection.trace { sql in
            trace.withLock { $0.append(sql) }
        }
        defer { connection.trace(nil) }
        let rows = fixture.bridge.loadMessageTail(sessionId: fixture.session, take: 60)
        connection.trace(nil)
        let selects = trace.withLock { $0 }.map { $0.uppercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("SELECT ") }
        #expect(selects.count == 2)
        let partRead = try #require(selects.first { $0.contains("FROM MESSAGE_PARTS") })
        #expect(!partRead.contains("LENGTH(CONTENT)"))
        #expect(!partRead.contains("CONTENT_LENGTH"))
        #expect(partRead.contains("LENGTH(TOOL_RESULT)"))
        #expect(rows.map(\.id) == ids)
        for row in rows {
            let id = row.id
            try #require(row.parts.count == 5)
            guard case let .text(visible) = row.parts[0],
                  case let .reasoning(reasoning) = row.parts[1],
                  case let .compiledContext(compiled) = row.parts[2],
                  case let .image(base64, _) = row.parts[3],
                  case let .toolCall(name, args, result, callID) = row.parts[4] else {
                Issue.record("Expected existing visible and deferred part shapes")
                return
            }
            #expect(visible == "Visible \(id)")
            #expect(reasoning.isEmpty && compiled.isEmpty && base64.isEmpty)
            #expect(name == "fixture" && args == "{}" && result == nil && callID == "call-\(id)")
            #expect(row.toolResultMeta["call-\(id)"]?.hasStoredResult == true)
            #expect(row.toolResultMeta["call-\(id)"]?.length == fixture.resultScalarCount)
            #expect(row.litePartRecordIDs == (0..<5).map { "\(id)-\($0)" })
        }
    }

    @Test("Report the matched local SQLite batch reads with and without unused content lengths")
    func comparativeRead() throws {
        let fixture = try Fixture(messageCount: 12)
        let db = fixture.database
        let ids = fixture.ids
        let expected = ids.count * 5
        let clock = ContinuousClock()
        // Warm both readers, then alternate order on one prebuilt database.
        _ = try db.getMessagePartsLite(messageIds: ids)
        _ = try db.getMessagePartsForHistoryDisplay(messageIds: ids)
        for sample in 0..<4 {
            for legacy in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                let start = clock.now
                let partCount: Int
                if legacy {
                    partCount = try db.getMessagePartsLite(messageIds: ids).values.reduce(0) { $0 + $1.count }
                } else {
                    partCount = try db.getMessagePartsForHistoryDisplay(messageIds: ids).values.reduce(0) { $0 + $1.count }
                }
                let elapsed = start.duration(to: clock.now)
                #expect(partCount == expected)
                print("P01_LOCAL_PART_READ sample=\(sample + 1) variant=\(legacy ? "length-on" : "length-off") "
                      + "parts=\(partCount) hiddenScalars=\(fixture.hiddenScalarCount) duration=\(elapsed)")
            }
        }
    }

    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let session = "local-history-fixture"
        let ids: [String]
        let hiddenScalarCount: Int
        let imageScalarCount: Int
        let resultScalarCount: Int

        init(messageCount: Int) throws {
            let database = DatabaseManager.createInMemory()
            self.database = database
            self.bridge = DatabaseBridge(db: database, projectHomeDirectory:
                TestDatabaseScratch.runnerRoot.appendingPathComponent("history-display-\(UUID())"))
            try #require(database.isInMemory && database.dbPath == ":memory:")
            _ = try #require(database.startupReadReceipt)
            let hidden = String(repeating: "🙂界a", count: 30_000)
            let image = "image/png|" + String(repeating: "AAAA", count: 60_000)
            let result = "Result🙂"
            hiddenScalarCount = hidden.unicodeScalars.count
            imageScalarCount = image.unicodeScalars.count
            resultScalarCount = result.unicodeScalars.count
            ids = (0..<messageCount).map { "row-\($0)" }
            let project = "/synthetic-history-display"
            try database.insertProject(id: project, name: "Fixture", path: project)
            try database.insertSession(id: session, projectId: project, title: "Fixture", directory: project)
            for id in ids {
                try database.insertMessage(id: id, sessionId: session, role: "assistant",
                                           content: "Visible \(id)", isFinished: true)
                try database.insertMessagePart(id: "\(id)-0", messageId: id, type: "text",
                                               content: "Visible \(id)", sequenceOrder: 0)
                try database.insertMessagePart(id: "\(id)-1", messageId: id, type: "reasoning",
                                               content: hidden, sequenceOrder: 1)
                try database.insertMessagePart(id: "\(id)-2", messageId: id, type: "compiled_context",
                                               content: hidden, sequenceOrder: 2)
                try database.insertMessagePart(id: "\(id)-3", messageId: id, type: "image",
                                               content: image, sequenceOrder: 3)
                try database.insertMessagePart(id: "\(id)-4", messageId: id, type: "tool_call",
                                               toolName: "fixture", toolArgs: "{}", toolResult: result,
                                               toolCallId: "call-\(id)", sequenceOrder: 4)
            }
            // A foreign row cannot enter the visible session's first page.
            try database.insertSession(id: "foreign", projectId: project, title: "Other", directory: project)
            try database.insertMessage(id: "other", sessionId: "foreign", role: "user", content: "Other")
        }
    }
}
