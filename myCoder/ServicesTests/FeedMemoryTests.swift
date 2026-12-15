import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("Feed Memory")
struct FeedMemoryTests {

    @Test("No pruning while inside the buffer zone — no row shifts, no flicker")
    func noPruneInsideBuffer() {
        let store = MessageStore(maxVisible: 30, pruneBuffer: 10)
        for i in 0..<39 {
            store.append(Message(id: "m\(i)", role: .user, content: "Msg \(i)"))
        }
        #expect(store.messages.count == 39)
        #expect(store.messages.first?.id == "m0")
    }

    @Test("Crossing the buffer trims old messages back to maxVisible in one batch")
    func batchPruneOnThreshold() {
        let store = MessageStore(maxVisible: 30, pruneBuffer: 10)
        for i in 0..<41 {
            store.append(Message(id: "m\(i)", role: .user, content: "Msg \(i)"))
        }
        #expect(store.messages.count == 30)
        #expect(store.messages.first?.id == "m11")
        #expect(store.messages.last?.id == "m40")
    }

    @Test("Old messages are kept while the user is reading history (not at bottom)")
    func noPruneWhenScrolledUp() {
        let store = MessageStore(maxVisible: 30, pruneBuffer: 10)
        store.isPinnedToBottom = false
        for i in 0..<60 {
            store.append(Message(id: "m\(i)", role: .user, content: "Msg \(i)"))
        }
        #expect(store.messages.count == 60)
        #expect(store.messages.first?.id == "m0")
    }

    @Test("Returning to the bottom applies the deferred prune")
    func deferredPruneAfterReturningToBottom() {
        let store = MessageStore(maxVisible: 30, pruneBuffer: 10)
        store.isPinnedToBottom = false
        for i in 0..<60 {
            store.append(Message(id: "m\(i)", role: .user, content: "Msg \(i)"))
        }
        store.isPinnedToBottom = true
        #expect(store.messages.count == 30)
        #expect(store.messages.last?.id == "m59")
    }

    @Test("Pruned history can be paged back in via load-earlier")
    func prunedHistoryReloadable() {
        let store = MessageStore(maxVisible: 30, pruneBuffer: 10)
        store.hasMoreMessages = false
        for i in 0..<41 {
            store.append(Message(id: "m\(i)", role: .user, content: "Msg \(i)"))
        }
        #expect(store.messages.count == 30)
        #expect(store.hasMoreMessages == true)
    }

    @Test("Chat panel keeps the store's bottom-pin state in sync")
    func chatPanelSyncsPinState() throws {
        let source = try RepoRoot.chatPanelSourceText
        // Current contract: the NSScrollView bridge reports the real offset
        // (one AppKit observer, not per-frame geometry preferences), and the
        // at-bottom result is pushed into the store. The flag only feeds the
        // scroll-to-bottom button and pruning — auto-attachment was removed
        // from the chat entirely (owner directive 2026-12-03), so the pin
        // never moves the scroll position anymore.
        #expect(source.contains("applyScrollSnapshot"))
        #expect(source.contains("messageStore.isPinnedToBottom = following"))
        #expect(!source.contains("followLatestContent"))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
