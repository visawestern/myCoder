import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("A synchronous message notification does not transfer ownership of an update")
struct MessageStoreReentrantUpdateTests {
    enum Change: CaseIterable, Sendable {
        case replacement, reordered, laneMove, duplicate, removed, crossChat, renewedID, sameRow
    }

    @Test(arguments: [false, true], Change.allCases)
    func notificationMayChangeTheFeedWithoutWritingTheWrongRow(detached: Bool, change: Change) {
        let intended = row("intended", time: 10)
        let decoy = row("decoy", time: 11)
        var writes: [(id: String, chat: String, body: String)] = []
        let writer = StreamingMessageWriter(write: { message, session in
            writes.append((message.id, session, message.content))
        }, schedule: { _, _ in Issue.record("Finished fixture row should write immediately") })
        let store = MessageStore(streamingWriter: writer)
        store.currentSessionID = "a"
        setLane([intended, decoy], detached: detached, in: store)
        var sends = 0
        let observer = store.objectWillChange.sink { [weak store] _ in
            guard let store else { return }
            sends += 1
            guard sends == 1 else { return }
            switch change {
            case .replacement:
                setLane([decoy], detached: detached, in: store)
            case .reordered:
                setLane([row("inserted", time: 12), decoy, intended], detached: detached, in: store)
            case .laneMove:
                setLane([decoy], detached: detached, in: store)
                setLane([intended], detached: !detached, in: store)
            case .duplicate:
                setLane([intended], detached: !detached, in: store)
            case .removed:
                store.feeds.removeValue(forKey: "a")
            case .crossChat:
                setLane([decoy], detached: detached, in: store)
                store.feeds["b"] = MessageStore.SessionFeed(messages: [intended])
            case .renewedID:
                setLane([row(intended.id, time: 13)], detached: detached, in: store)
            case .sameRow:
                break
            }
        }
        defer { observer.cancel() }
        var mutationCount = 0
        store.update(id: intended.id) { message in
            mutationCount += 1
            #expect(message.id == intended.id)
            message.content = "updated body"
        }
        writer.flushAll()
        #expect(sends == 1)

        let rendered = store.feeds["a"]?.messages ?? []
        let detachedRows = store.feeds["a"]?.detachedStreaming ?? []
        let local = rendered + detachedRows
        #expect(!local.contains { $0.id != intended.id && $0.content != "original" })
        if change == .reordered || change == .laneMove || change == .sameRow {
            #expect(mutationCount == 1)
            #expect(writes.map(\.id) == [intended.id])
            #expect(writes.map(\.chat) == ["a"])
            #expect(writes.map(\.body) == ["updated body"])
            #expect(local.first { $0.id == intended.id }?.content == "updated body")
        } else {
            #expect(mutationCount == 0)
            #expect(writes.isEmpty)
            #expect(local.allSatisfy { $0.content == "original" })
        }
        #expect(store.feeds["b"]?.messages.first?.content != "updated body")
    }

    @Test func backgroundAndAlreadyCoalescedUpdatesStillWriteWithoutSynchronousPublication() {
        var selectedWrites: [String] = []
        let writer = StreamingMessageWriter(write: { message, _ in selectedWrites.append(message.id) }, schedule: { _, _ in })
        let store = MessageStore(streamingWriter: writer)
        store.currentSessionID = "a"
        store.feeds["b"] = MessageStore.SessionFeed(messages: [row("background", time: 10)])
        store.feeds["a"] = MessageStore.SessionFeed(messages: [
            Message(id: "coalesced", role: .assistant, content: "original", isStreaming: true, timestamp: Date(timeIntervalSince1970: 10))
        ])
        store.lastStreamingPublishAt = .infinity
        store.isStreamingPublishScheduled = true
        let observer = store.objectWillChange.sink { _ in Issue.record("No synchronous publication was due") }
        defer { observer.cancel() }
        store.update(id: "background") { $0.content = "background update" }
        store.update(id: "coalesced") { $0.content = "coalesced update" }
        writer.flushAll()
        #expect(selectedWrites == ["background", "coalesced"])
        #expect(store.feeds["b"]?.messages.first?.content == "background update")
        #expect(store.feeds["a"]?.messages.first?.content == "coalesced update")
        #expect(store.isStreamingPublishScheduled)
    }

    private func row(_ id: String, time: TimeInterval) -> Message {
        Message(id: id, role: .assistant, content: "original", isFinished: true, timestamp: Date(timeIntervalSince1970: time))
    }

    private func setLane(_ rows: [Message], detached: Bool, in store: MessageStore) {
        var feed = store.feeds["a"] ?? MessageStore.SessionFeed()
        if detached { feed.detachedStreaming = rows }
        else { feed.messages = rows }
        store.feeds["a"] = feed
    }
}
