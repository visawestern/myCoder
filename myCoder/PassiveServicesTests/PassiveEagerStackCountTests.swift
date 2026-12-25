import Foundation
import SwiftUI
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Ordinary passive eager-stack decision count")
struct PassiveEagerStackCountTests {
    private final class CountedHistory: MessageHistoryBridging, Sendable {
        private struct CountState: Sendable {
            var reported: Int
            var sessions: [String] = []
        }

        let rows: [Message]
        private let count: Mutex<CountState>

        init(total: Int) {
            // Finished synthetic reasoning only: no active writer, external
            // source, user profile, Markdown prose, attachment or tool route.
            rows = (0..<total).map { index in
                Message(id: "m\(index)", role: .assistant, content: "",
                    reasoning: "Synthetic reasoning \(index)", isFinished: true)
            }
            count = Mutex(.init(reported: total))
        }

        var countSessions: [String] { count.withLock { $0.sessions } }

        func reportTotal(_ total: Int) { count.withLock { $0.reported = total } }

        func loadMessageTail(sessionId: String, take: Int?) -> [Message] {
            take.map { Array(rows.suffix($0)) } ?? rows
        }

        func messageCount(sessionId: String) -> Int {
            count.withLock {
                $0.sessions.append(sessionId)
                return $0.reported
            }
        }

        func userMessageCountBefore(sessionId: String, index: Int) -> Int { 0 }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { [] }

        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            Issue.record("The stack decision must not page older rows")
            return ([], false)
        }

        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            Issue.record("The stack decision must not page newer rows")
            return ([], false)
        }

        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? {
            guard let index = rows.firstIndex(where: { $0.id == messageID }) else { return nil }
            let start = max(0, index - before)
            let end = min(rows.count, index + after + 1)
            return MessageWindow(messages: Array(rows[start..<end]), startIndex: start, totalCount: rows.count)
        }

        func saveMessage(_ message: Message, sessionId: String) { Issue.record("Unexpected synthetic history write") }
        func deleteMessage(id: String) -> Bool { Issue.record("Unexpected synthetic history deletion"); return false }
    }

    private func makeStore(_ history: CountedHistory) -> MessageStore {
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer invocation") })
        return MessageStore(streamingWriter: writer, bridge: history,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false))
    }

    private func close(_ store: MessageStore) {
        store.scheduleMarkdownPrewarm(for: [])
        store.renderedPrewarmTask?.cancel()
        store.currentSessionID = nil
    }

    @Test("A known large local tail never repeats the already completed history count",
          arguments: [ChatScrollLogic.eagerFeedLimit + 1, 4_000])
    func largeKnownTail(total: Int) {
        let history = CountedHistory(total: total)
        let store = makeStore(history)
        defer { close(store) }
        store.loadFromDatabase(sessionId: "large", limit: ChatWindowLogic.initialTail)
        #expect(store.messages.count == ChatWindowLogic.initialTail)
        #expect(store.visibleTotalMessageCount == total)
        #expect(history.countSessions == ["large"])
        // Even a lower concurrent stored count cannot make max(loaded,
        // storedCount) qualify for eager when the visible tail proves long.
        history.reportTotal(0)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(history.countSessions == ["large"])
    }

    @Test("The exact eager boundary still queries the stored count and freezes the same decision",
          arguments: [ChatScrollLogic.eagerFeedLimit, ChatScrollLogic.eagerFeedLimit + 1])
    func boundaryStillUsesPersistedCount(reported: Int) {
        let history = CountedHistory(total: ChatScrollLogic.eagerFeedLimit)
        let store = makeStore(history)
        defer { close(store) }
        store.loadFromDatabase(sessionId: "boundary", limit: ChatWindowLogic.initialTail)
        #expect(store.visibleTotalMessageCount == ChatScrollLogic.eagerFeedLimit)
        #expect(history.countSessions == ["boundary"])
        history.reportTotal(reported)
        let expected = ChatScrollLogic.usesEagerFeedStack(totalMessageCount: reported)
        #expect(store.visibleUsesEagerFeedStack == expected)
        #expect(history.countSessions == ["boundary", "boundary"])
        history.reportTotal(reported == ChatScrollLogic.eagerFeedLimit ? reported + 1 : reported - 1)
        #expect(store.visibleUsesEagerFeedStack == expected)
        #expect(history.countSessions == ["boundary", "boundary"])
    }

    @Test("The real middle-window transition conservatively stays lazy without another history count")
    func middleWindowAndEmptyControl() {
        let history = CountedHistory(total: 100)
        let store = makeStore(history)
        defer { close(store) }
        #expect(store.visibleUsesEagerFeedStack)
        #expect(history.countSessions.isEmpty)
        store.loadFromDatabase(sessionId: "middle", limit: ChatWindowLogic.initialTail)
        #expect(history.countSessions == ["middle"])
        #expect(store.visibleTotalMessageCount == 100)
        // Don't freeze a stack beforehand: exercise the first decision on
        // the actual ordinary middle window produced by the local bridge.
        let jumped = store.jumpToMessage(sessionId: "middle", messageID: "m10")
        #expect(jumped && store.hasNewerMessages)
        #expect(store.visibleTotalMessageCount == Int.max)
        #expect(!store.visibleUsesEagerFeedStack)
        #expect(history.countSessions == ["middle"])
    }
}
