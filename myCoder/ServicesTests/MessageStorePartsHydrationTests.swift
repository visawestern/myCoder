import Combine
import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Lazy heavy parts belong to one visible history row")
struct MessageStorePartsHydrationTests {
    private let session = "fixture-chat"
    private let otherSession = "fixture-other-chat"
    private let messageID = "fixture-message"

    private func owner(text: String) throws -> DatabaseBridge {
        let db = DatabaseManager(inMemory: true)
        for id in [session, otherSession] {
            try db.insertSession(id: id, projectId: "fixture-project", title: id, directory: "/fixture")
        }
        try db.insertMessage(id: messageID, sessionId: session, role: "assistant", content: "fixture-answer")
        try db.insertMessagePart(id: "common-reason-row", messageId: messageID, type: "reasoning",
                                 content: text, sequenceOrder: 0)
        try db.insertMessagePart(id: "common-text-row", messageId: messageID, type: "text",
                                 content: "stored text", sequenceOrder: 1)
        return DatabaseBridge(db: db)
    }

    private func show(_ owner: DatabaseBridge, in store: MessageStore) {
        store.currentSessionID = session
        store.feeds[session] = MessageStore.SessionFeed(messages: owner.loadMessages(sessionId: session))
    }

    private func hydrate(_ store: MessageStore, owner: DatabaseBridge, visitID: UUID? = nil) {
        store.hydrateVisibleMessageParts(messageID: messageID, sessionID: session,
                                         visitID: visitID ?? store.partsHydrationVisitID, ownedBy: owner)
    }

    private func reasoning(_ store: MessageStore) -> String? {
        guard case let .reasoning(text)? = store.messages.first?.parts.first else { return nil }
        return text
    }

    @Test func onlyExactOwnerHydratesWithoutWritingOrReopening() throws {
        let a = try owner(text: "alpha fixture")
        let b = try owner(text: "beta fixture")
        let sameDBDifferentBridge = DatabaseBridge(db: a.db)
        var queued = 0
        let writer = StreamingMessageWriter(write: { _, _ in queued += 1 }, schedule: { _, _ in })
        let left = MessageStore(streamingWriter: writer, bridge: a)
        let right = MessageStore(bridge: b)
        show(a, in: left)
        show(b, in: right)
        var changes = 0
        let subscription = left.objectWillChange.sink { _ in changes += 1 }
        defer { subscription.cancel() }

        hydrate(left, owner: b)
        hydrate(left, owner: sameDBDifferentBridge)
        #expect(reasoning(left) == "")
        #expect(reasoning(right) == "")
        #expect(changes == 0)
        hydrate(left, owner: a)
        #expect(reasoning(left) == "alpha fixture")
        #expect(reasoning(right) == "")
        hydrate(left, owner: a)
        writer.flushAll()
        #expect(changes == 1)
        #expect(queued == 0)
        hydrate(right, owner: b)
        #expect(reasoning(right) == "beta fixture")
    }

    @Test func staleVisitAndDetachedRowsCannotHydrate() throws {
        let a = try owner(text: "alpha fixture")
        let store = MessageStore(bridge: a)
        show(a, in: store)
        let firstVisit = store.partsHydrationVisitID
        store.currentSessionID = otherSession
        hydrate(store, owner: a, visitID: firstVisit)
        store.currentSessionID = session
        hydrate(store, owner: a, visitID: firstVisit)
        #expect(reasoning(store) == "")
        let detached = try #require(store.messages.first)
        var emptyFeed = MessageStore.SessionFeed()
        emptyFeed.detachedStreaming = [detached]
        store.feeds[session] = emptyFeed
        hydrate(store, owner: a)
        #expect(store.messages.isEmpty)
        guard case .reasoning("")? = store.feeds[session]?.detachedStreaming.first?.parts.first else {
            Issue.record("Lazy hydration must never touch the detached stash")
            return
        }
    }

    @Test func physicalSessionAndOrderedPartIdentityMustStillMatch() throws {
        let a = try owner(text: "alpha fixture")
        let store = MessageStore(bridge: a)
        show(a, in: store)
        // The public writer refuses to reassign IDs. Simulate a stale feed
        // observing a physical row move only inside this in-memory fixture.
        let connection = try #require(a.db.db)
        try connection.run("UPDATE messages SET session_id = ? WHERE id = ? AND session_id = ?",
                           otherSession, messageID, session)
        try #require(connection.changes == 1)
        hydrate(store, owner: a)
        #expect(reasoning(store) == "")
        try connection.run("UPDATE messages SET session_id = ? WHERE id = ? AND session_id = ?",
                           session, messageID, otherSession)
        try #require(connection.changes == 1)
        try a.db.insertMessagePart(id: "new-row", messageId: messageID, type: "reasoning",
                                   content: "same kind, different stored row", sequenceOrder: 0)
        try a.db.insertMessagePart(id: "common-reason-row", messageId: messageID, type: "reasoning",
                                   content: "same id, moved row", sequenceOrder: 2)
        hydrate(store, owner: a)
        #expect(reasoning(store) == "")
    }

    @Test func placeholdingNeverOverwritesNewerContentOrMergesDifferentShape() throws {
        let a = try owner(text: "alpha fixture")
        let store = MessageStore(bridge: a)
        show(a, in: store)
        let subscription = store.objectWillChange.sink { [weak store] _ in
            store?.feeds[session]?.messages[0].parts[1] = .text("newer visible text")
        }
        hydrate(store, owner: a)
        subscription.cancel()
        #expect(reasoning(store) == "alpha fixture")
        guard case .text("newer visible text")? = store.messages.first?.parts.last else {
            Issue.record("Hydration lost a newer visible part")
            return
        }

        show(a, in: store)
        store.feeds[session]?.messages[0].parts[1] = .routeInfo(chips: ["different shape"])
        hydrate(store, owner: a)
        #expect(reasoning(store) == "")

        show(a, in: store)
        let replacement = store.objectWillChange.sink { [weak store] _ in
            store?.feeds[session]?.messages[0].litePartRecordIDs = ["replacement", "shape"]
        }
        hydrate(store, owner: a)
        replacement.cancel()
        #expect(reasoning(store) == "", "A synchronous replacement must discard the older read")
    }

    @Test func cancelledAndLiveAssistantReadsLeaveThePlaceholderUntouched() async throws {
        let a = try owner(text: "alpha fixture")
        let store = MessageStore(bridge: a)
        show(a, in: store)
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            hydrate(store, owner: a)
        }.value
        #expect(reasoning(store) == "")
        store.feeds[session]?.messages[0].isFinished = false
        // A running turn may temporarily have its text-streaming flag down.
        hydrate(store, owner: a)
        #expect(reasoning(store) == "")
    }
}
