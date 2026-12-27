import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class NativeTailFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// An ordinary ChatPanel with the ordinary probe, real lazy stack and
/// per-workspace scroll bridge. No live chat, provider or key window.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct OrdinaryChatNativeTailFollowTests {
    private final class Geometry {
        var frames: [String: CGRect] = [:]
    }

    @Test("One physical pixel in a mounted ordinary long chat vetoes late tail growth; the exact bottom still follows",
          .enabled(if: AppLog.scopedTestLogDestination != nil))
    func lateGrowthDoesNotPullTheReaderToTail() async throws {
        try #require(TestRunDetector.isRunningTests)
        let log = try #require(AppLog.scopedTestLogDestination, "Run with an explicit validated test scratch")
        _ = NSApplication.shared
        let defaults = TestDefaults("ordinary-native-tail-follow")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = DatabaseManager.createInMemory()
        let database = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: database,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: database, environment: environment)
        let transport = try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        defer { transport.invalidateAndCancel() }
        try #require(db.isInMemory && !state.serverConnected && state.selectedWorkspace == nil)
        var chat = state.createStandaloneSession(title: "Native tail fixture")
        // No local repository or user workspace participates in this fixture.
        chat.directory = ""
        try seedMessages(db: db, chatID: chat.id)
        state.upsertSession(chat)

        let geometry = Geometry()
        let store = MessageStore(bridge: database)
        let view = ChatPanelView(messageStore: store) { _ in }
            .onPreferenceChange(ChatRowFrameKey.self) { geometry.frames = $0 }
            .environmentObject(state)
            .environment(environment)
            .environment(state.uiServices)
            .defaultAppStorage(defaults)
        let frame = NSRect(x: -19000, y: -19000, width: 890, height: 570)
        let window = NativeTailFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        let bridge = environment.chatScrollBridge
        try #require(bridge !== ChatScrollBridge.shared)
        try await waitForLayout(window) {
            store.loadedSessionID == chat.id && bridge.scrollView?.window === window
                && atBottom(bridge) && geometry.frames["u149"] != nil
        }
        try #require(!store.visibleUsesEagerFeedStack)
        // The production explicit opening has bounded retries up to 0.5s;
        // exercise automatic content growth after that opening has settled.
        try await settleTicks(window, count: 42)
        let scroll = try #require(bridge.scrollView)
        let document = try #require(scroll.documentView)
        try #require(scroll.window === window && document.isFlipped && atBottom(bridge))
        let starting = bridge.currentSnapshot(), pixel = 1 / bridge.scrollBackingScale
        try #require(pixel.isFinite && pixel > 0 && starting.maxOffsetY > 200)
        let anchor = try #require(geometry.frames["u149"])
        try #require(anchor.maxY > starting.offsetY && anchor.minY < starting.offsetY + starting.viewportHeight)

        // Use the same bound native clip AppKit delivers notifications for,
        // not a mocked snapshot or an event posted to the user's session.
        move(bridge: bridge, scroll: scroll, target: starting.maxOffsetY - pixel)
        let up = bridge.currentSnapshot()
        try #require(abs(up.maxOffsetY - up.offsetY - pixel) < pixel / 10)
        let readingY = anchor.minY - up.offsetY
        // The next text part changes before the deferred scroll sample.
        updateTail(store, chatID: chat.id, lines: 10)
        try await waitForLayout(window) { bridge.currentSnapshot().maxOffsetY > up.maxOffsetY + 70 }
        try await settleTicks(window, count: 16)
        let grown = bridge.currentSnapshot()
        let sameAnchor = try #require(geometry.frames["u149"])
        #expect(bridge.scrollView === scroll && scroll.documentView === document)
        #expect(abs(grown.offsetY - up.offsetY) < pixel)
        #expect(abs(sameAnchor.minY - grown.offsetY - readingY) < pixel)
        #expect(!store.isPinnedToBottom)
        #expect(!atBottom(bridge))

        // Positive control: only an actual return to this document's exact
        // bottom re-arms follow. Wait for the gesture window, then grow again.
        move(bridge: bridge, scroll: scroll, target: grown.maxOffsetY)
        try await waitForLayout(window) { store.isPinnedToBottom && atBottom(bridge) }
        try await settleTicks(window, count: 25)
        let resumed = bridge.currentSnapshot()
        updateTail(store, chatID: chat.id, lines: 18)
        try await waitForLayout(window) {
            bridge.currentSnapshot().maxOffsetY > resumed.maxOffsetY + 50 && atBottom(bridge)
        }
        #expect(bridge.scrollView === scroll && scroll.documentView === document)
        #expect(store.isPinnedToBottom)
        try OrdinaryNavigationTestIsolation.requireOpeningLog(log, sessionID: chat.id)
        print("P01 ordinary native tail: pixel=\(pixel), reader delta=\(grown.offsetY - up.offsetY), "
              + "anchor delta=\(sameAnchor.minY - grown.offsetY - readingY)")
    }

    /// - Input: synthetic in-memory database and its one real local chat.
    /// - Output: 150 user/reply pairs, making the ordinary panel choose its lazy feed.
    /// - What: the latest request and reply have independent stable IDs.
    /// - Dependencies: the regular stored-message schema.
    private func seedMessages(db: DatabaseManager, chatID: String) throws {
        try db.inTransaction {
            for index in 0..<150 {
                try db.insertMessage(id: "u\(index)", sessionId: chatID, role: "user",
                                     content: "Saved question \(index)", isFinished: true)
                try db.insertMessage(id: "a\(index)", sessionId: chatID, role: "assistant",
                                     content: "Saved answer \(index)", isFinished: true)
            }
        }
    }

    /// - Input: fixture store and number of lines for the same last answer.
    /// - Output: normal production content revision; no new simulated model request.
    /// - What: drives both the feed's update observer and real native document growth.
    /// - Dependencies: MessageStore.update.
    private func updateTail(_ store: MessageStore, chatID: String, lines: Int) {
        let text = (0..<lines).map { "Reply line \($0)." }.joined(separator: "\n\n")
        store.update(id: "a149", in: chatID) {
            $0.content = text
            $0.parts = [.text(text)]
        }
    }

    /// - Input: exact fixture clip and intended navigation offset.
    /// - Output: its measured native movement and the ordinary gesture bookkeeping.
    /// - What: the change arrives through AppKit, without posting input or calling the HTTP API.
    /// - Dependencies: test's already-bound workspace bridge.
    private func move(bridge: ChatScrollBridge, scroll: NSScrollView, target: CGFloat) {
        let before = bridge.currentSnapshot()
        bridge.noteUserScrollIntent(towardTail: target > before.offsetY)
        let version = bridge.userScrollInputVersion
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: target))
        scroll.reflectScrolledClipView(clip)
        bridge.confirmBottomCommand(version, requestedOffset: target, before: before,
                                    after: bridge.currentSnapshot(), in: scroll)
    }

    private func atBottom(_ bridge: ChatScrollBridge) -> Bool {
        let current = bridge.currentSnapshot()
        return current.viewportHeight > 0 && ChatScrollLogic.isAtPhysicalBottom(
            offsetY: current.offsetY, maxOffsetY: current.maxOffsetY, backingScale: bridge.scrollBackingScale)
    }

    private func waitForLayout(_ window: NSWindow, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await settleTicks(window, count: 1)
        }
        try #require(condition())
    }

    private func settleTicks(_ window: NSWindow, count: Int) async throws {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
    }
}
