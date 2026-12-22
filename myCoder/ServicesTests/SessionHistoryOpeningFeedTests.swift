import Foundation
import Testing
@testable import MyCoderServices

@MainActor
@Suite("Chat History Opening Feed")
struct SessionHistoryOpeningFeedTests {
    @Test("Reopening a chat cancels its old loader without detaching its populated feed")
    func populatedSameChatIsKept() {
        let feed = Fixture("chat-a", feeds: ["chat-a": ["a-original", "a-live"]])
        let oldOpening = feed.openingHistoryID

        let opening = feed.beginOpeningHistory(sessionID: "chat-a") {
            Issue.record("Same-chat refresh detached the visible feed or reset its rows")
        }

        #expect(feed.events == [.cancel, .publishOpening, .publishLoader("chat-a")])
        #expect(feed.currentSessionID == "chat-a")
        #expect(feed.visibleRows == ["a-original", "a-live"])
        #expect(feed.openingHistoryID == opening && opening != oldOpening)
        #expect(feed.loadingSessionID == "chat-a")
    }

    @Test("An empty feed takes the normal detach and reset path even on the same owner")
    func emptySameChatResets() {
        let feed = Fixture("chat-a", feeds: ["chat-a": []])
        let opening = feed.beginOpeningHistory(sessionID: "chat-a") {
            feed.recordReset()
        }
        #expect(feed.events == [.cancel, .detach, .bind("chat-a"), .reset("chat-a"),
                                .publishOpening, .publishLoader("chat-a")])
        #expect(feed.visibleRows.isEmpty)
        #expect(feed.openingHistoryID == opening && feed.loadingSessionID == "chat-a")
    }

    @Test("Switching owners and returning keeps separate feeds and never reuses a loader ID")
    func roundTripChangesOwner() {
        let saved = ["chat-a": ["same-id: A"], "chat-b": ["same-id: B"]]
        let feed = Fixture("chat-a", feeds: saved)
        let first = feed.openingHistoryID
        let second = feed.beginOpeningHistory(sessionID: "chat-b") {
            #expect(feed.visibleRows == ["same-id: B"])
            feed.recordReset()
        }
        let third = feed.beginOpeningHistory(sessionID: "chat-a") {
            #expect(feed.visibleRows == ["same-id: A"])
            feed.recordReset()
        }
        #expect(second != first && third != first && third != second)
        #expect(feed.events == [.cancel, .detach, .bind("chat-b"), .reset("chat-b"),
                                .publishOpening, .publishLoader("chat-b"),
                                .cancel, .detach, .bind("chat-a"), .reset("chat-a"),
                                .publishOpening, .publishLoader("chat-a")])
        #expect(feed.feeds == saved)
        #expect(feed.openingHistoryID == third && feed.loadingSessionID == "chat-a")
    }

    private enum Event: Equatable {
        case cancel, detach, bind(String), reset(String), publishOpening, publishLoader(String)
    }

    @MainActor
    private final class Fixture: SessionHistoryOpeningFeed {
        var events: [Event] = []
        let feeds: [String: [String]]
        var currentSessionID: String? {
            didSet { if let currentSessionID { events.append(.bind(currentSessionID)) } }
        }
        var openingHistoryID: UUID? {
            didSet { if openingHistoryID != nil { events.append(.publishOpening) } }
        }
        var loadingSessionID: String? {
            didSet { if let loadingSessionID { events.append(.publishLoader(loadingSessionID)) } }
        }
        var visibleRows: [String] { currentSessionID.flatMap { feeds[$0] } ?? [] }
        var hasOpeningHistoryRows: Bool { !visibleRows.isEmpty }

        init(_ chat: String, feeds: [String: [String]]) {
            self.feeds = feeds
            currentSessionID = chat
            openingHistoryID = UUID()
            loadingSessionID = chat
        }

        func cancelOpeningHistory() {
            events.append(.cancel)
            openingHistoryID = nil
            loadingSessionID = nil
        }

        func detach() {
            events.append(.detach)
            currentSessionID = nil
            loadingSessionID = nil
        }

        func recordReset() {
            events.append(.reset(currentSessionID ?? "not bound"))
        }
    }
}
