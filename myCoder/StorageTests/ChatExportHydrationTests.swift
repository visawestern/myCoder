import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Chat export fills only owned, matching, terminal history")
struct ChatExportHydrationTests {
    private func insertChat(_ db: DatabaseManager, chat: String, message: String) throws {
        try db.insertMessage(id: message, sessionId: chat, role: "assistant",
                             content: "Visible \(message)", isFinished: true)
    }

    private func result(_ message: Message) -> String? {
        for part in message.parts {
            if case let .toolCall(_, _, output, _) = part { return output }
        }
        return nil
    }

    @Test("A reused tool row ID cannot inject the result from a different chat")
    func conflictingCallIDCannotLeak() throws {
        let db = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: db)
        try insertChat(db, chat: "A", message: "a")
        try insertChat(db, chat: "B", message: "b")
        try db.insertMessagePart(id: "shared", messageId: "a", type: "tool_call", toolName: "list_dir",
                                 toolArgs: #"{"path":"first"}"#, toolResult: "A_RESULT",
                                 toolCallId: "shared", sequenceOrder: 0)
        let retained = try #require(bridge.loadMessages(sessionId: "A").first)
        #expect(retained.toolResultMeta["shared"]?.hasStoredResult == true)

        // Simulate a stale snapshot after the previously owned row has been
        // explicitly removed and its ID reused. The live save must not transfer it.
        try db.deleteMessageParts(messageId: "a")
        try db.insertMessagePart(id: "shared", messageId: "b", type: "tool_call", toolName: "list_dir",
                                 toolArgs: #"{"path":"second"}"#, toolResult: "B_RESULT",
                                 toolCallId: "shared", sequenceOrder: 0)
        let liveB = try #require(bridge.loadMessages(sessionId: "B").first)
        #expect(try db.getToolResults(callIDs: ["shared"])["shared"] == "B_RESULT",
                "A global lookup would fetch the wrong result for retained A")
        let outputA = try #require(bridge.hydrateExportSnapshot([retained], ownedBySession: "A").first)
        let outputB = try #require(bridge.hydrateExportSnapshot([liveB], ownedBySession: "B").first)
        #expect(outputA.content == "Visible a")
        #expect(result(outputA) == nil)
        #expect(result(outputB) == "B_RESULT")
        #expect(result(retained) == nil && result(liveB) == nil, "never mutate the live feed")
    }

    @Test("One owner-filtered read fills heavy parts and legacy empty results, not foreign messages")
    func batchesOwnedRowsOnly() throws {
        let db = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: db)
        try insertChat(db, chat: "A", message: "a1")
        try insertChat(db, chat: "A", message: "a2")
        try insertChat(db, chat: "B", message: "b")
        try db.insertMessagePart(id: "legacy", messageId: "a1", type: "tool_call", toolName: "list_dir",
                                 toolArgs: #"{"path":"legacy"}"#, toolResult: "",
                                 toolCallId: "", sequenceOrder: 0)
        try db.insertMessagePart(id: "reason", messageId: "a2", type: "reasoning",
                                 content: "owned heavy part", sequenceOrder: 0)
        try db.insertMessagePart(id: "foreign", messageId: "b", type: "reasoning",
                                 content: "foreign heavy part", sequenceOrder: 0)
        let a = bridge.loadMessages(sessionId: "A")
        let b = bridge.loadMessages(sessionId: "B")
        let connection = try #require(db.db)
        var reads = 0
        connection.trace { _ in reads += 1 }
        let output = bridge.hydrateExportSnapshot(a + b, ownedBySession: "A")
        connection.trace(nil)

        #expect(reads == 1)
        let legacy = try #require(output.first { $0.id == "a1" }?.parts.first)
        if case let .toolCall(_, args, output, id) = legacy {
            #expect(args == #"{"path":"legacy"}"# && output == "" && id == "legacy")
        } else {
            Issue.record("Legacy tool call disappeared")
        }
        let heavy = try #require(output.first { $0.id == "a2" }?.parts.first)
        let foreign = try #require(output.first { $0.id == "b" }?.parts.first)
        if case let .reasoning(ownedText) = heavy, case let .reasoning(foreignText) = foreign {
            #expect(ownedText == "owned heavy part" && foreignText.isEmpty)
        } else {
            Issue.record("Reasoning part layout changed")
        }
        #expect(try db.getMessagePartsFull(messageIds: ["a1"], ownedBySession: "A")["a1"]?.first?.toolResult == nil)
    }

    @Test("An active or paused row keeps its visible pending tool snapshot without any SQLite query")
    func activeAndPausedDoNotReadStoredParts() throws {
        let db = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: db)
        try insertChat(db, chat: "A", message: "a")
        try db.insertMessagePart(id: "pending", messageId: "a", type: "tool_call", toolName: "list_dir",
                                 toolArgs: "old arguments", toolResult: "old result",
                                 toolCallId: "pending", sequenceOrder: 0)
        let lite = try #require(bridge.loadMessages(sessionId: "A").first)
        var active = lite
        active.isFinished = false
        active.setStreaming(true)
        active.parts = [.toolCall(name: "list_dir", args: "live arguments", result: nil, callID: "pending")]
        var paused = active
        paused.setStreaming(false)
        let connection = try #require(db.db)
        var reads = 0
        connection.trace { _ in reads += 1 }
        let output = bridge.hydrateExportSnapshot([active, paused], ownedBySession: "A")
        connection.trace(nil)
        #expect(reads == 0)
        #expect(output.map(\.isStreaming) == [true, false])
        #expect(output.allSatisfy { !$0.isFinished && result($0) == nil })
        for row in output {
            guard case let .toolCall(_, args, _, _) = row.parts.first else {
                Issue.record("Pending call disappeared")
                continue
            }
            #expect(args == "live arguments")
        }
    }

    @Test("A row with a changed physical layout or a newer inline result is not overwritten")
    func staleLayoutAndNewerContent() throws {
        let db = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: db)
        try insertChat(db, chat: "A", message: "a")
        try db.insertMessagePart(id: "old-row", messageId: "a", type: "tool_call", toolName: "list_dir",
                                 toolArgs: "stored arguments", toolResult: "old result",
                                 toolCallId: "same-call", sequenceOrder: 0)
        let retained = try #require(bridge.loadMessages(sessionId: "A").first)
        var newer = retained
        newer.parts = [.toolCall(name: "list_dir", args: "{}", result: "newer inline", callID: "same-call")]
        let preserved = try #require(bridge.hydrateExportSnapshot([newer], ownedBySession: "A").first)
        #expect(result(preserved) == "newer inline")

        try db.deleteMessageParts(messageId: "a")
        try db.insertMessagePart(id: "different-row", messageId: "a", type: "tool_call", toolName: "list_dir",
                                 toolArgs: "replacement", toolResult: "replacement result",
                                 toolCallId: "same-call", sequenceOrder: 0)
        let output = try #require(bridge.hydrateExportSnapshot([retained], ownedBySession: "A").first)
        #expect(result(output) == nil)
    }
}
