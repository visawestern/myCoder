import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport
import MyCoderTestSupport

@Suite("Stored chat message ownership")
struct MessageSaveOwnershipTests {
    @Test("A colliding save cannot move a message or replace its parts")
    func deniedCrossChatWriteLeavesOwnerAndPayloadUnchanged() throws {
        let scratch = try TestDatabaseScratch.directory("message-save-ownership")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let path = scratch.appendingPathComponent("fixture.sqlite").path
        let writer = try Connection(path)
        let backup = try #require(db.db).backup(usingConnection: writer)
        try backup.step()
        backup.finish()
        db.db = writer
        defer { db.db = nil }
        let reader = try Connection(path, readonly: true)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: "fixture-project", name: "Fixture", path: scratch.path)
        for session in ["owner", "other"] {
            try db.insertSession(id: session, projectId: "fixture-project", title: session, directory: scratch.path)
        }

        let row = Message(id: "same-id", role: .assistant, content: "owner text",
                          parts: [.text("owner part")], isFinished: true)
        #expect(bridge.saveMessageReportingFailure(row, sessionId: "owner"))
        let rowid = try reader.scalar("SELECT rowid FROM messages WHERE id = 'same-id'") as? Int64

        let errors = SendableBox<[String]>([])
        let collision = Message(id: row.id, role: .user, content: "foreign text",
                                parts: [.text("foreign part")], isFinished: true)
        let accepted = AppLog.$failureSink.withValue({ line in errors.mutate { $0.append(line) } }) {
            bridge.saveMessageReportingFailure(collision, sessionId: "other")
        }
        #expect(!accepted)
        #expect(errors.value.count == 1)
        #expect(errors.value.first?.contains("Save message to chat history") == true)
        #expect(try reader.scalar("SELECT session_id FROM messages WHERE id = 'same-id'") as? String == "owner")
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'same-id'") as? String == "owner text")
        #expect(try reader.scalar("SELECT content FROM message_parts WHERE message_id = 'same-id'") as? String == "owner part")

        // Same-owner updates must remain idempotent and retain the row's position.
        var updated = row
        updated.content = "owner update"
        updated.parts = [.text("owner new part")]
        #expect(bridge.saveMessageReportingFailure(updated, sessionId: "owner"))
        #expect(try reader.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 1)
        #expect(try reader.scalar("SELECT rowid FROM messages WHERE id = 'same-id'") as? Int64 == rowid)
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'same-id'") as? String == "owner update")
        #expect(try reader.scalar("SELECT content FROM message_parts WHERE message_id = 'same-id'") as? String == "owner new part")
    }

    @Test("A late save cannot replace a part owned by another message", arguments: [false, true])
    func conflictingPartRollsBackFinalSnapshot(sameChat: Bool) throws {
        let scratch = try TestDatabaseScratch.directory("part-save-ownership")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        let writer = try #require(db.db)
        let reader = try Connection(url.path, readonly: true)
        let origin = "origin-chat"
        let neighbor = sameChat ? origin : "neighbor-chat"
        let callID = "provider-call-0"
        try db.insertProject(id: "fixture", name: "Fixture", path: scratch.path)
        for chat in Set([origin, neighbor]) {
            try db.insertSession(id: chat, projectId: "fixture", title: chat, directory: scratch.path)
        }

        let old = Message(id: "a", role: .assistant, content: "old A",
                          isStreaming: true, parts: [.text("old A part")], isFinished: false)
        let other = Message(id: "b", role: .assistant, content: "B", isFinished: true)
        try #require(bridge.saveMessageReportingFailure(old, sessionId: origin))
        try #require(bridge.saveMessageReportingFailure(other, sessionId: neighbor))
        let part = MessagePartContent.toolCall(name: "fixture_tool", args: "{}", result: "A result", callID: callID)
        var generatedPartID: String?
        try bridge.saveMessagePart(part, messageId: old.id, sequenceOrder: 1) { id, _, _, _, _, _, _, _, _ in
            generatedPartID = id
        }
        let physicalID = try #require(generatedPartID)
        // An already stored or imported physical ID can collide even with the new format.
        try writer.run("""
            INSERT INTO message_parts(id, message_id, type, tool_name, tool_result, tool_call_id, sequence_order)
            VALUES (?, 'b', 'tool_call', 'fixture_tool', 'B result', ?, 0)
            """, physicalID, callID)
        let oldPartRowID = try reader.scalar("SELECT rowid FROM message_parts WHERE id = ?", physicalID) as? Int64
        #expect(oldPartRowID != nil)

        // The publisher missed a concurrent save. Its final snapshot may not steal the part.
        let stopped = Message(id: old.id, role: .assistant, content: "final A",
                              parts: [.text("new A part"), part], isFinished: true, wasInterrupted: true)
        let errors = SendableBox<[String]>([])
        let accepted = AppLog.$failureSink.withValue({ line in errors.mutate { $0.append(line) } }) {
            bridge.saveMessageReportingFailure(stopped, sessionId: origin)
        }
        #expect(!accepted)
        #expect(errors.value.count == 1)
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'a'") as? String == "old A")
        #expect(try reader.scalar("SELECT is_finished FROM messages WHERE id = 'a'") as? Int64 == 0)
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'b'") as? String == "B")
        let aParts = try db.getMessageParts(messageId: old.id)
        #expect(aParts.map(\.content) == ["old A part"])
        #expect(try reader.scalar("SELECT message_id FROM message_parts WHERE id = ?", physicalID) as? String == other.id)
        #expect(try reader.scalar("SELECT tool_result FROM message_parts WHERE id = ?", physicalID) as? String == "B result")

        // A legitimate late result for the original physical part still updates it.
        try db.insertMessagePart(id: physicalID, messageId: other.id, type: "tool_call", toolName: "fixture_tool",
                                 toolResult: "B final result", toolCallId: callID, sequenceOrder: 0)
        #expect(try reader.scalar("SELECT rowid FROM message_parts WHERE id = ?", physicalID) as? Int64 == oldPartRowID)
        #expect(try reader.scalar("SELECT tool_result FROM message_parts WHERE id = ?", physicalID) as? String == "B final result")
        #expect(try reader.scalar("SELECT COUNT(*) FROM message_parts") as? Int64 == 2)

        // Reopening the file is the final receipt: no transient UI-only state can pass this.
        db.disconnectForReset()
        let reopened = try Connection(url.path, readonly: true)
        #expect(try reopened.scalar("SELECT content FROM messages WHERE id = 'a'") as? String == "old A")
        #expect(try reopened.scalar("SELECT tool_result FROM message_parts WHERE id = ?", physicalID) as? String == "B final result")
    }


    @Test("Reused provider call IDs retain both messages, with owned reads and stable physical IDs",
          arguments: [false, true])
    func repeatedLogicalIDKeepsBothResults(sameChat: Bool) throws {
        let scratch = try TestDatabaseScratch.directory("logical-part-id")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let a = "chat-a", b = sameChat ? a : "chat-b"
        let call = "provider:α-0"
        let writerA = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        let writerB = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: "fixture", name: "Fixture", path: scratch.path)
        for chat in Set([a, b]) {
            try db.insertSession(id: chat, projectId: "fixture", title: chat, directory: scratch.path)
        }
        func snapshot(_ messageID: String, output: String?) -> Message {
            Message(id: messageID, role: .assistant, content: messageID,
                    parts: [.toolCall(name: "fixture_tool", args: "{}", result: output, callID: call)],
                    isFinished: true)
        }

        // A pre-existing v0 physical ID remains unchanged, including the logical ID.
        try db.insertMessage(id: "legacy", sessionId: b, role: "assistant", content: "old")
        try db.insertMessagePart(id: call, messageId: "legacy", type: "tool_call", toolName: "fixture_tool",
                                 toolResult: "legacy result", toolCallId: call, sequenceOrder: 0)
        #expect(try db.getToolResults(callIDs: [call]) == [call: "legacy result"])

        // A reused ID with no result yet must not accidentally hydrate legacy's value.
        guard writerA.saveMessageReportingFailure(snapshot("a", output: nil), sessionId: a) else {
            Issue.record("The first repeated logical ID must save while pending")
            return
        }
        #expect(try db.getToolResults(callIDs: [call]).isEmpty)
        guard writerB.saveMessageReportingFailure(snapshot("b", output: "B result"), sessionId: b) else {
            Issue.record("The second repeated logical ID must save")
            return
        }
        guard writerA.saveMessageReportingFailure(snapshot("a", output: "A result"), sessionId: a) else {
            Issue.record("The pending first part must accept its final snapshot")
            return
        }

        let partA = try #require(db.getMessageParts(messageId: "a").first)
        let partB = try #require(db.getMessageParts(messageId: "b").first)
        let legacy = try #require(db.getMessageParts(messageId: "legacy").first)
        #expect(Set([partA.id, partB.id, legacy.id]).count == 3)
        #expect([partA.toolCallId, partB.toolCallId, legacy.toolCallId] == [call, call, call])
        #expect(legacy.id == call && legacy.toolResult == "legacy result")
        #expect(partA.toolResult == "A result" && partB.toolResult == "B result")
        #expect(try db.getToolResults(callIDs: [call]).isEmpty)
        #expect(try db.getOwnedToolResult(partID: partA.id, callID: call, toolName: "fixture_tool",
                                          messageID: "a", sessionID: a) == "A result")
        #expect(try db.getOwnedToolResult(partID: partB.id, callID: call, toolName: "fixture_tool",
                                          messageID: "a", sessionID: a) == nil)

        guard writerB.saveMessageReportingFailure(snapshot("b", output: "B final"), sessionId: b) else {
            Issue.record("An existing part must accept its owner’s update")
            return
        }
        #expect(try db.getMessageParts(messageId: "b").map(\.id) == [partB.id])
        db.disconnectForReset()
        db.reopenAfterReset()
        for (id, session, result) in [("a", a, "A result"), ("b", b, "B final"), ("legacy", b, "legacy result")] {
            let row = try #require(writerA.loadMessages(sessionId: session).first(where: { $0.id == id }))
            let export = try #require(writerA.hydrateExportSnapshot([row], ownedBySession: session).first)
            let exportedPart = try #require(export.parts.first)
            guard case let .toolCall(name, _, output, callID) = exportedPart else {
                Issue.record("Missing exported tool part in \(id)")
                continue
            }
            #expect(export.parts.count == 1 && name == "fixture_tool")
            #expect(output == result && callID == call)
        }
    }

}
