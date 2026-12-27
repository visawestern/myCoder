import Dispatch
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Local chat tail and navigator load independently")
struct LocalOpeningNavigatorTests {
    @Test func firstRowsAreVisibleBeforeNavigatorFinishes() async throws {
        let bridge = NavigatorBridge()
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "A", limit: 1, deferNavigator: true)
        let read = try #require(store.openingNavigatorRead)
        var starts = bridge.started.makeAsyncIterator()
        let didStart = await starts.next()
        #expect(didStart != nil)
        #expect(store.messages.map(\.id) == ["recent-A"])
        #expect(store.windowStart == 5)
        #expect(store.hasMoreMessages)
        #expect(store.navigatorIndex.map(\.id) == ["recent-A"])
        #expect(store.presentedNavigatorIndex.isEmpty)

        bridge.resumeRead.signal()
        await read.value
        #expect(store.navigatorIndex.map(\.id) == ["older-A", "recent-A"])
        #expect(store.presentedNavigatorIndex.map(\.ordinal) == [1, 2])
        #expect(store.olderUserMessageCount == 1)
        #expect(store.messages.map(\.id) == ["recent-A"])
        #expect(store.windowStart == 5)
    }

    @Test func oldNavigatorCannotPublishAfterReturningToTheSameChat() async throws {
        let bridge = NavigatorBridge()
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "A", limit: 1, deferNavigator: true)
        let read = try #require(store.openingNavigatorRead)
        var starts = bridge.started.makeAsyncIterator()
        let didStart = await starts.next()
        #expect(didStart != nil)

        store.loadFromDatabase(sessionId: "B", limit: 1)
        #expect(store.messages.map(\.id) == ["recent-B"])
        #expect(store.navigatorIndex.map(\.id) == ["older-B", "recent-B"])
        store.currentSessionID = "A"
        #expect(store.navigatorIndex.map(\.id) == ["recent-A"])
        bridge.resumeRead.signal()
        await read.value

        #expect(store.currentSessionID == "A")
        #expect(store.messages.map(\.id) == ["recent-A"])
        #expect(store.navigatorIndex.map(\.id) == ["recent-A"])
        #expect(store.feeds["B"]?.navigatorIndex.map(\.id) == ["older-B", "recent-B"])
    }

    @Test func warmNavigatorRemainsVisibleWhileItsIndexIsRefreshed() async throws {
        let bridge = NavigatorBridge()
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "B", limit: 1)
        let existing = store.presentedNavigatorIndex
        #expect(existing.map(\.id) == ["older-B", "recent-B"])

        store.loadFromDatabase(sessionId: "B", limit: 1, deferNavigator: true)
        #expect(store.presentedNavigatorIndex == existing)
        let read = try #require(store.openingNavigatorRead)
        await read.value
        #expect(store.presentedNavigatorIndex == existing)
    }

    @Test func sameVisitDeletionOutsideTailRejectsAnAlreadyCapturedIndex() async throws {
        let bridge = NavigatorBridge()
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "A", limit: 1, deferNavigator: true)
        let read = try #require(store.openingNavigatorRead)
        var starts = bridge.started.makeAsyncIterator()
        let didCaptureSnapshot = await starts.next()
        #expect(didCaptureSnapshot != nil)

        // The detached read captured older-A; no row or tail index contains it.
        #expect(store.navigatorIndex.map(\.id) == ["recent-A"])
        #expect(store.remove(id: "older-A", includingUnloaded: true))
        #expect(store.windowStart == 4)
        #expect(store.hasMoreMessages)
        #expect(store.presentedNavigatorIndex.isEmpty)
        bridge.resumeRead.signal()
        await read.value

        #expect(bridge.readCount(for: "A") == 2)
        #expect(store.currentSessionID == "A")
        #expect(store.messages.map(\.id) == ["recent-A"])
        #expect(store.presentedNavigatorIndex.map(\.id) == ["recent-A"])
        #expect(store.olderUserMessageCount == 0)
        #expect(store.windowStart == 4)
    }

    @Test func removingLastEarlierRowUpdatesWarmBoundaryWithoutPrepending() {
        let bridge = NavigatorBridge(paddingCount: 0)
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "B", limit: 1)
        #expect(store.windowStart == 1)
        #expect(store.hasMoreMessages)
        #expect(store.olderUserMessageCount == 1)

        #expect(store.remove(id: "older-B", includingUnloaded: true))
        #expect(store.windowStart == 0)
        #expect(!store.hasMoreMessages)
        #expect(store.olderUserMessageCount == 0)
        #expect(store.messages.map(\.id) == ["recent-B"])
        #expect(store.presentedNavigatorIndex.map(\.id) == ["recent-B"])
    }

    @Test func foreignOrMissingRowDoesNotMoveTheCurrentWindow() {
        let bridge = NavigatorBridge()
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "B", limit: 1)
        #expect(store.windowStart == 5)
        #expect(store.remove(id: "older-A", includingUnloaded: true))
        #expect(!store.remove(id: "missing", includingUnloaded: true))
        #expect(store.windowStart == 5)
        #expect(store.olderUserMessageCount == 1)
        #expect(store.messages.map(\.id) == ["recent-B"])
        #expect(store.presentedNavigatorIndex.map(\.id) == ["older-B", "recent-B"])
    }

    @Test func longColdTailDoesNotRepeatDatabaseCountWhenChoosingLazyStack() {
        let bridge = NavigatorBridge(paddingCount: 400)
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "B", limit: 1)

        #expect(store.visibleTotalMessageCount == 402)
        #expect(bridge.countReads(for: "B") == 1)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(bridge.countReads(for: "B") == 1)
        #expect(store.messages.map(\.id) == ["recent-B"])
        #expect(store.visibleWindowStart == 401)
    }

    @Test func shortButFragmentedTailStillKeepsOneLazyDocument() {
        let bridge = NavigatorBridge(paddingCount: 110, tailCount: ChatWindowLogic.initialTail)
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "B", limit: ChatWindowLogic.initialTail)

        let resident = store.messages.map(\.id)
        #expect(resident.count == ChatWindowLogic.initialTail)
        #expect(store.visibleTotalMessageCount == 112)
        #expect(store.visibleWindowStart == 52)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(bridge.countReads(for: "B") == 2)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(bridge.countReads(for: "B") == 2)
        #expect(store.messages.map(\.id) == resident)
    }

    private final class NavigatorBridge: LocalHistoryMessagePositionReading {
        let resumeRead = DispatchSemaphore(value: 0)
        let started: AsyncStream<Bool>
        private let onStart: AsyncStream<Bool>.Continuation

        private struct State: Sendable {
            var deletions: Set<String> = []
            var reads: [String: Int] = [:]
            var countReads: [String: Int] = [:]
        }
        private let state = Mutex(State())
        private let paddingCount: Int
        private let tailCount: Int

        init(paddingCount: Int = 4, tailCount: Int = 1) {
            self.paddingCount = paddingCount
            self.tailCount = tailCount
            let (stream, continuation) = AsyncStream<Bool>.makeStream()
            started = stream
            onStart = continuation
        }

        func loadMessageTail(sessionId: String, take: Int?) -> [Message] {
            state.withLock { state in
                orderedIDs(sessionId, excluding: state.deletions).suffix(min(tailCount, max(0, take ?? tailCount))).map { id in
                    Message(id: id, role: id.hasPrefix("assistant-") ? .assistant : .user,
                            content: id == "recent-\(sessionId)" ? "Latest" : id, isFinished: true)
                }
            }
        }
        private func orderedIDs(_ sessionID: String, excluding deleted: Set<String>) -> [String] {
            let middle = (0..<paddingCount).map { "assistant-\(sessionID)-\($0)" }
            return (["older-\(sessionID)"] + middle + ["recent-\(sessionID)"]).filter { !deleted.contains($0) }
        }

        func messageCount(sessionId: String) -> Int {
            state.withLock { state in
                state.countReads[sessionId, default: 0] += 1
                return orderedIDs(sessionId, excluding: state.deletions).count
            }
        }
        func countReads(for sessionID: String) -> Int {
            state.withLock { $0.countReads[sessionID, default: 0] }
        }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int {
            state.withLock {
                orderedIDs(sessionId, excluding: $0.deletions).prefix(max(0, index))
                    .filter { !$0.hasPrefix("assistant-") }.count
            }
        }
        func localMessagePosition(sessionID: String, messageID: String) -> Int? {
            state.withLock { orderedIDs(sessionID, excluding: $0.deletions).firstIndex(of: messageID) }
        }
        func readCount(for sessionId: String) -> Int {
            state.withLock { $0.reads[sessionId] ?? 0 }
        }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] {
            let (entries, isFirstRead) = state.withLock { state in
                let count = (state.reads[sessionId] ?? 0) + 1
                let id = "older-\(sessionId)"
                state.reads[sessionId] = count
                let entries = state.deletions.contains(id)
                    ? [] : [UserMessageIndexEntry(id: id, ordinal: 1, preview: "Old")]
                return (entries, count == 1)
            }
            if sessionId == "A", isFirstRead {
                onStart.yield(true)
                onStart.finish()
                // Block after capture so a later deletion can make this
                // particular result obsolete without blocking the UI actor.
                guard resumeRead.wait(timeout: .now() + .seconds(10)) == .success else { return [] }
            }
            return entries
        }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            (messages: [], hasMore: false)
        }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            (messages: [], hasMore: false)
        }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { nil }
        func saveMessage(_ message: Message, sessionId: String) {}
        func deleteMessage(id: String) -> Bool {
            state.withLock {
                guard orderedIDs("A", excluding: $0.deletions).contains(id) ||
                      orderedIDs("B", excluding: $0.deletions).contains(id) else { return false }
                return $0.deletions.insert(id).inserted
            }
        }
    }
}
