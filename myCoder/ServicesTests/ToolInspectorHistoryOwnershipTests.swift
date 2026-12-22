import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Lazy inspector output belongs to a visible stored tool part")
struct ToolInspectorHistoryOwnershipTests {
    private let session = "tool-inspector-chat"
    private let otherSession = "tool-inspector-other-chat"
    private let message = "tool-inspector-message"
    private let persistedPart = "owned-tool-part"
    private let callID = "fixture-call-id"

    private func database(result: String, persistedCallID: String?, name: String? = "read_file") throws -> DatabaseBridge {
        let db = DatabaseManager(inMemory: true)
        for id in [session, otherSession] {
            try db.insertSession(id: id, projectId: "fixture-project", title: id, directory: "/fixture")
        }
        try db.insertMessage(id: message, sessionId: session, role: "assistant", content: "fixture")
        try db.insertMessagePart(id: persistedPart, messageId: message, type: "tool_call",
                                 toolName: name, toolArgs: "{}", toolResult: result,
                                 toolCallId: persistedCallID, sequenceOrder: 0)
        return DatabaseBridge(db: db)
    }

    private func show(_ owner: DatabaseBridge, in store: MessageStore) throws -> [String] {
        store.currentSessionID = session
        store.feeds[session] = MessageStore.SessionFeed(messages: owner.loadMessages(sessionId: session))
        return try #require(store.messages.first?.litePartRecordIDs)
    }

    private func step(name: String = "read_file", callID: String? = nil,
                      inline: String? = nil) -> ToolCallInspectorStep {
        ToolCallInspectorStep(id: "fixture-step", name: name, args: "{}", result: inline,
                              callID: callID ?? self.callID, hasStoredResult: true)
    }

    private func receipt(_ store: MessageStore, step: ToolCallInspectorStep? = nil) -> ToolResultReadReceipt? {
        guard let row = store.messages.first else { return nil }
        return ToolResultReadLogic.receipt(for: step ?? self.step(), eligible: ToolResultReadLogic.eligibleParts(in: row),
                                           snapshotID: row.liteToolResultSnapshotID)
    }

    private func load(_ store: MessageStore, owner: DatabaseBridge, records: [String],
                      visit: UUID? = nil, step: ToolCallInspectorStep? = nil) -> String? {
        guard store.messages.first?.litePartRecordIDs == records,
              let receipt = receipt(store, step: step) else { return nil }
        return store.visibleToolResult(messageID: message, receipt: receipt,
                                       sessionID: session, visitID: visit ?? store.partsHydrationVisitID, ownedBy: owner)
    }

    @Test func independentOwnersKeepIdenticalIDsSeparate() throws {
        let a = try database(result: "alpha fixture", persistedCallID: callID)
        let b = try database(result: "beta fixture", persistedCallID: callID)
        var writes = 0
        let wire = StreamingMessageWriter(write: { _, _ in writes += 1 }, schedule: { _, _ in })
        let left = MessageStore(streamingWriter: wire, bridge: a)
        let right = MessageStore(bridge: b)
        let aRecords = try show(a, in: left)
        let bRecords = try show(b, in: right)
        #expect(aRecords == bRecords)

        #expect(load(left, owner: a, records: aRecords) == "alpha fixture")
        #expect(load(right, owner: b, records: bRecords) == "beta fixture")
        #expect(load(left, owner: b, records: aRecords) == nil)
        #expect(load(left, owner: DatabaseBridge(db: a.db), records: aRecords) == nil)
        let unbound = MessageStore()
        _ = try show(a, in: unbound)
        #expect(load(unbound, owner: a, records: aRecords) == nil)
        wire.flushAll()
        #expect(writes == 0)
    }

    @Test func oldVisitCancelledAndDetachedDoNotRead() async throws {
        let a = try database(result: "alpha fixture", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let firstVisit = store.partsHydrationVisitID
        store.currentSessionID = otherSession
        #expect(load(store, owner: a, records: records, visit: firstVisit) == nil)
        store.currentSessionID = session
        #expect(load(store, owner: a, records: records, visit: firstVisit) == nil)
        let cancelled = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return load(store, owner: a, records: records)
        }.value
        #expect(cancelled == nil)
        let original = try #require(store.messages.first)
        var detached = MessageStore.SessionFeed()
        detached.detachedStreaming = [original]
        store.feeds[session] = detached
        #expect(load(store, owner: a, records: records) == nil)
    }

    @Test func replacedPartAndMovedMessageNeverFallBackToAnotherCall() throws {
        let a = try database(result: "alpha fixture", persistedCallID: callID)
        try #require(a.db.isInMemory)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        #expect(load(store, owner: a, records: records) == "alpha fixture")
        let otherMessage = "other-message"
        try a.db.insertMessage(id: otherMessage, sessionId: otherSession, role: "assistant", content: "fixture")
        // Replace the synthetic part, rather than asking the protected upsert to move its owner.
        try a.db.deleteMessageParts(messageId: message)
        try a.db.insertMessagePart(id: persistedPart, messageId: otherMessage, type: "tool_call",
                                   toolName: "read_file", toolArgs: "{}", toolResult: "other fixture",
                                   toolCallId: callID, sequenceOrder: 0)
        #expect(try a.db.getOwnedToolResult(partID: persistedPart, callID: callID, toolName: "read_file",
                                            messageID: otherMessage, sessionID: otherSession) == "other fixture")
        #expect(load(store, owner: a, records: records) == nil)
        try a.db.deleteMessageParts(messageId: otherMessage)
        try a.db.insertMessagePart(id: persistedPart, messageId: message, type: "tool_call",
                                   toolName: "read_file", toolArgs: "{}", toolResult: "updated fixture",
                                   toolCallId: callID, sequenceOrder: 0)
        #expect(load(store, owner: a, records: records) == "updated fixture")
        // Only the fixture moves the physical row; the production writer
        // must still refuse attempts to save a message to a different chat.
        let connection = try #require(a.db.db)
        try connection.run("UPDATE messages SET session_id = ? WHERE id = ? AND session_id = ?",
                           otherSession, message, session)
        try #require(connection.changes == 1)
        #expect(try a.db.getOwnedToolResult(partID: persistedPart, callID: callID, toolName: "read_file",
                                            messageID: message, sessionID: otherSession) == "updated fixture")
        #expect(load(store, owner: a, records: records) == nil)
    }

    @Test func unknownReceiptWrongToolAndDuplicateIdentityAreUnavailable() throws {
        let a = try database(result: "alpha fixture", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        #expect(load(store, owner: a, records: ["not-the-saved-part"]) == nil)
        #expect(load(store, owner: a, records: records, step: step(name: "other_tool")) == nil)
        store.feeds[session]?.messages[0].parts.append(.toolCall(
            name: "read_file", args: "{}", result: nil, callID: callID))
        let duplicate = records + ["same-id-second-part"]
        store.feeds[session]?.messages[0].litePartRecordIDs = duplicate
        #expect(load(store, owner: a, records: duplicate) == nil)
    }

    @Test func currentProjectionCannotDisplayOrCopyAnIneligibleMemoWithoutRequestingAgain() throws {
        let a = try database(result: "first fixture", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let old = try #require(receipt(store))
        let memo = [old: try #require(load(store, owner: a, records: records))]
        let original = try #require(store.messages.first)
        func projection(_ row: Message, step: ToolCallInspectorStep) -> String? {
            ToolResultReadLogic.projectMemo(onto: [step], eligible: ToolResultReadLogic.eligibleParts(in: row),
                                            snapshotID: row.liteToolResultSnapshotID, memo: memo).first?.result
        }
        #expect(projection(original, step: step()) == "first fixture")

        var changed = original
        changed.toolResultMeta[callID] = ToolResultMeta(callID: callID, hasStoredResult: false, length: 0)
        #expect(projection(changed, step: step()) == nil)
        changed = original
        changed.parts[0] = .toolCall(name: "different_tool", args: "{}", result: nil, callID: callID)
        #expect(projection(changed, step: step(name: "different_tool")) == nil)
        changed = original
        changed.parts.append(changed.parts[0])
        changed.litePartRecordIDs = records + ["another-part"]
        #expect(projection(changed, step: step()) == nil)
        changed = original
        changed.liteToolResultSnapshotID = nil
        #expect(projection(changed, step: step()) == nil)
    }

    @Test func sameLengthReplacementRequiresANewSnapshotButAVisibleCopyHasStableReceipt() throws {
        let a = try database(result: "alpha", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let old = try #require(receipt(store))
        let one = try #require(load(store, owner: a, records: records))
        var visibleCopy = try #require(store.messages.first)
        visibleCopy.content = "same in-memory snapshot, another visible update"
        store.feeds[session]?.messages[0] = visibleCopy
        #expect(receipt(store) == old)
        try a.db.insertMessagePart(id: persistedPart, messageId: message, type: "tool_call",
                                   toolName: "read_file", toolArgs: "{}", toolResult: "bravo",
                                   toolCallId: callID, sequenceOrder: 0)
        #expect(try show(a, in: store) == records)
        let current = try #require(receipt(store))
        #expect(current.part == old.part)
        #expect(current.snapshotID != old.snapshotID)
        let row = try #require(store.messages.first)
        let projected = ToolResultReadLogic.projectMemo(
            onto: [step()], eligible: ToolResultReadLogic.eligibleParts(in: row),
            snapshotID: row.liteToolResultSnapshotID, memo: [old: one])
        #expect(projected.first?.result == nil)
        #expect(store.visibleToolResult(messageID: message, receipt: old, sessionID: session,
                                        visitID: store.partsHydrationVisitID, ownedBy: a) == nil)
        #expect(load(store, owner: a, records: records) == "bravo")
    }

    @Test func fallbackStepperIDCannotBorrowAMatchingCallIDInAnySpoiler() throws {
        let a = try database(result: "owned fixture", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let selected = try #require(receipt(store))
        let row = try #require(store.messages.first)
        let memo = [selected: try #require(load(store, owner: a, records: records))]
        let eligible = ToolResultReadLogic.eligibleParts(in: row)
        for legacyID: String? in [nil, ""] {
            let unowned = ToolCallInspectorStep(id: callID, name: "different_tool", args: "{}", result: nil,
                                                callID: legacyID, hasStoredResult: true)
            let single = ToolResultReadLogic.projectMemo(onto: [unowned], eligible: eligible,
                                                         snapshotID: row.liteToolResultSnapshotID, memo: memo)
            let grouped = ToolResultReadLogic.projectMemo(onto: [step(), unowned], eligible: eligible,
                                                          snapshotID: row.liteToolResultSnapshotID, memo: memo)
            #expect(single.first?.result == nil)
            #expect(grouped.first?.result == "owned fixture")
            #expect(grouped.last?.result == nil)
            #expect(!ToolCallInspectorLogic.copyText(for: single).contains("owned fixture"))
            #expect(ToolCallInspectorLogic.copyText(for: grouped).components(separatedBy: "owned fixture").count == 2)
        }
    }

    @Test func rightfulNewAvailabilityDoesNotDependOnAStaleRenderedFlag() throws {
        let a = try database(result: "newly available fixture", persistedCallID: callID)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let row = try #require(store.messages.first)
        let eligible = ToolResultReadLogic.eligibleParts(in: row)
        let stale = ToolCallInspectorStep(id: "stale-render", name: "read_file", args: "{}", result: nil, callID: callID)
        let inlineEmpty = ToolCallInspectorStep(id: "inline", name: "read_file", args: "{}", result: "", callID: callID)
        let wrong = ToolCallInspectorStep(id: "wrong", name: "wrong_tool", args: "{}", result: nil, callID: callID)
        #expect(ToolResultReadLogic.refreshingOwnedAvailability(in: [stale], eligible: eligible,
                                                              snapshotID: nil).first?.hasStoredResult == false)
        let refreshed = ToolResultReadLogic.refreshingOwnedAvailability(
            in: [stale, inlineEmpty, wrong], eligible: eligible, snapshotID: row.liteToolResultSnapshotID)
        let nowAvailable = try #require(refreshed.first)
        #expect(nowAvailable.hasStoredResult)
        #expect(load(store, owner: a, records: records, step: nowAvailable) == "newly available fixture")
        #expect(refreshed[1].result == "")
        #expect(!refreshed[1].hasStoredResult)
        #expect(load(store, owner: a, records: records, step: refreshed[1]) == nil)
        #expect(!refreshed[2].hasStoredResult)
    }

    @Test func nullableLegacyToolNameAndEffectiveIDsKeepTheirOwnBoundResult() throws {
        for legacyCallID: String? in [nil, ""] {
            let a = try database(result: "legacy fixture", persistedCallID: legacyCallID, name: nil)
            let store = MessageStore(bridge: a)
            let records = try show(a, in: store)
            #expect(load(store, owner: a, records: records, step: step(name: "", callID: persistedPart)) == "legacy fixture")
            #expect(load(store, owner: a, records: records, step: step(callID: persistedPart)) == nil)
            #expect(try a.db.getOwnedToolResult(partID: persistedPart, callID: persistedPart, toolName: "",
                                               messageID: message, sessionID: otherSession) == nil)
            #expect(try a.db.getOwnedToolResult(partID: persistedPart, callID: "", toolName: "",
                                               messageID: message, sessionID: session) == nil)
        }
    }

    @Test func legacyEffectiveIDEmptyStoredResultAndInlineValueRemainValid() throws {
        let a = try database(result: "", persistedCallID: nil)
        let store = MessageStore(bridge: a)
        let records = try show(a, in: store)
        let legacyStep = step(callID: persistedPart)
        #expect(load(store, owner: a, records: records, step: legacyStep) == "")
        store.feeds[session]?.messages[0].litePartRecordIDs = nil
        let inline = step(inline: "current inline bytes")
        #expect(load(store, owner: a, records: records, step: inline) == nil)
        #expect(ToolCallRequestLogic.displayResult(for: inline, results: [callID: "unrelated fixture"]) == "current inline bytes")
    }
}
