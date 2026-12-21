import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Project history preserves archive part identity")
struct ProjectHistoryPartOwnershipTests {
    private let call = "legacy:provider-零"

    private func open(_ file: String, in scratch: URL) throws -> ProjectDatabaseManager {
        try ProjectDatabaseManager.openConnection(
            atFileURL: scratch.appendingPathComponent(file + ".sqlite"),
            projectPath: scratch.path,
            tablePrefix: "p_0123456789abcdef"
        )
    }

    private func insertToolMessage(
        in db: ProjectDatabaseManager, chat: String, id: String, result: String,
        scoped: Bool = false, physicalID: String? = nil, logicalID: String? = nil
    ) throws {
        try db.insertSession(id: chat, title: chat, directory: db.projectPath)
        try db.insertMessage(id: id, sessionId: chat, role: "assistant", content: result,
                             createdAt: Date(timeIntervalSince1970: 1_800_000_001))
        if scoped {
            let bridge = DatabaseBridge(db: DatabaseManager(inMemory: true))
            try bridge.saveMessagePart(.toolCall(name: "fixture_tool", args: "{}", result: result, callID: call),
                                       messageId: id, sequenceOrder: 0, insert: db.insertMessagePart)
        } else {
            try db.insertMessagePart(id: physicalID ?? call, messageId: id, type: "tool_call",
                                     toolName: "fixture_tool", toolResult: result, toolCallId: logicalID ?? call,
                                     sequenceOrder: 0)
        }
    }

    @Test("Two legacy archives with repeated logical tool IDs preserve both owners", arguments: [false, true])
    func mergeLegacyOverlap(sameChat: Bool) throws {
        let dir = try TestDatabaseScratch.directory("archive-logical-part")
        defer { TestDatabaseScratch.cleanup(dir) }
        let a = try open("source-a", in: dir)
        let b = try open("source-b", in: dir)
        let dest = try open("destination", in: dir)
        let chatB = sameChat ? "A" : "B"
        try insertToolMessage(in: a, chat: "A", id: "message-a", result: "Result A")
        try insertToolMessage(in: b, chat: chatB, id: "message-b", result: "Result B")
        try dest.insertSession(id: "existing", title: "Unrelated", directory: dir.path)
        try dest.insertMessage(id: "untouched", sessionId: "existing", role: "user", content: "Keep this")
        let inputA = try ProjectHistoryExporter.export(from: a)
        let inputB = try ProjectHistoryExporter.export(from: b)
        try ProjectHistoryExporter.importBundle(inputA, into: dest)
        try ProjectHistoryExporter.importBundle(inputB, into: dest)
        try ProjectHistoryExporter.importBundle(inputA, into: dest)
        try ProjectHistoryExporter.importBundle(inputB, into: dest)

        let reopened = try open("destination", in: dir)
        let aRows = try reopened.getMessageParts(messageId: "message-a")
        let bRows = try reopened.getMessageParts(messageId: "message-b")
        #expect(aRows.map(\.id) == [call])
        #expect(aRows.map(\.toolResult) == ["Result A"])
        #expect(bRows.count == 1 && bRows.first?.id != call)
        #expect(bRows.map(\.toolResult) == ["Result B"])
        #expect(bRows.map(\.toolCallId) == [call])
        #expect(try reopened.getMessages(sessionId: "existing").map(\.content) == ["Keep this"])
        #expect(try a.getMessageParts(messageId: "message-a").map(\.id) == [call])
        #expect(try b.getMessageParts(messageId: "message-b").map(\.id) == [call])

        // The resulting v1 JSON bundle preserves the stable remapped row and
        // the unchanged legacy row on a second fresh database.
        let copy = try open("copy", in: dir)
        let exported = try ProjectHistoryExporter.export(from: reopened)
        try ProjectHistoryExporter.importBundle(exported, into: copy)
        #expect(try copy.getMessageParts(messageId: "message-a").map(\.id) == [call])
        #expect(try copy.getMessageParts(messageId: "message-b").map(\.id) == bRows.map(\.id))
        #expect(try copy.getMessageParts(messageId: "message-b").map(\.toolCallId) == [call])
    }

    @Test("Old and scoped archives update one existing tool slot in either order", arguments: [false, true])
    func mergeSameOwnerFormats(scopedFirst: Bool) throws {
        let dir = try TestDatabaseScratch.directory("archive-slot-update")
        defer { TestDatabaseScratch.cleanup(dir) }
        let old = try open("old", in: dir)
        let scoped = try open("scoped", in: dir)
        let dest = try open("destination", in: dir)
        try insertToolMessage(in: old, chat: "A", id: "message", result: "Old result")
        try insertToolMessage(in: scoped, chat: "A", id: "message", result: "Scoped result", scoped: true)
        let inputs = try [old, scoped].map { try ProjectHistoryExporter.export(from: $0) }
        let ordered = scopedFirst ? Array(inputs.reversed()) : inputs
        try ProjectHistoryExporter.importBundle(ordered[0], into: dest)
        let firstKey = try #require(dest.getMessageParts(messageId: "message").first?.id)
        try ProjectHistoryExporter.importBundle(ordered[1], into: dest)
        let reopened = try open("destination", in: dir)
        let parts = try reopened.getMessageParts(messageId: "message")
        #expect(parts.map(\.id) == [firstKey])
        #expect(parts.map(\.toolCallId) == [call])
        #expect(parts.map(\.toolResult) == [scopedFirst ? "Old result" : "Scoped result"])
    }

    @Test("True owner or incompatible physical conflicts roll back the archive merge",
          arguments: [false, true])
    func incompatibleArchiveLeavesExistingData(reusedMessageID: Bool) throws {
        let dir = try TestDatabaseScratch.directory("archive-owner-conflict")
        defer { TestDatabaseScratch.cleanup(dir) }
        let incoming = try open("incoming", in: dir)
        let dest = try open("destination", in: dir)
        try insertToolMessage(in: dest, chat: "owner", id: "existing", result: "Original result")
        let newID = reusedMessageID ? "existing" : "separate"
        try insertToolMessage(in: incoming, chat: "incoming", id: newID, result: "Incoming result",
                              physicalID: call, logicalID: "unrelated-call")
        try incoming.insertMessage(id: "preceding", sessionId: "incoming", role: "user", content: "Earlier row",
                                   createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try ProjectHistoryExporter.export(from: incoming)
        do {
            try ProjectHistoryExporter.importBundle(data, into: dest)
            Issue.record("An incompatible owner must refuse the import")
        } catch { /* The outer transaction must roll back every staged row. */ }

        let reopened = try open("destination", in: dir)
        #expect(try reopened.getAllSessions().map(\.id) == ["owner"])
        #expect(try reopened.getMessages(sessionId: "owner").map(\.content) == ["Original result"])
        #expect(try reopened.getMessages(sessionId: "incoming").isEmpty)
        #expect(try reopened.getMessageParts(messageId: "existing").map(\.toolResult) == ["Original result"])
        if !reusedMessageID {
            #expect(try reopened.getMessageParts(messageId: newID).isEmpty)
        }
    }
}
