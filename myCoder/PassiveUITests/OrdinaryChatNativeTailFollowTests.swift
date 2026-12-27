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

    #if DEBUG
    @MainActor
    private final class OpeningProbe {
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false
        var waiting: Bool { waiter != nil }
        var publications: [[String]] = []

        func holdNavigator() async {
            guard !released else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func releaseNavigator() {
            released = true
            let read = waiter
            waiter = nil
            read?.resume()
        }
    }

    @Test("The first ordinary lazy feed shows ten turns before navigation and keeps its native last row in place",
          .enabled(if: AppLog.scopedTestLogDestination != nil))
    func delayedNavigatorKeepsFirstVisibleTailInPlace() async throws {
        try #require(TestRunDetector.isRunningTests)
        let log = try #require(AppLog.scopedTestLogDestination)
        _ = NSApplication.shared
        let defaults = TestDefaults("ordinary-native-delayed-navigator")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = DatabaseManager.createInMemory()
        let database = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: database,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: database, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        let bridge = environment.chatScrollBridge
        try #require(db.isInMemory && !state.serverConnected && state.selectedWorkspace == nil)
        try #require(bridge !== ChatScrollBridge.shared && bridge.scrollView == nil)
        var chat = state.createStandaloneSession(title: "Delayed local navigator")
        chat.directory = ""
        try seedMessages(db: db, chatID: chat.id)
        state.upsertSession(chat)

        let store = MessageStore(bridge: database)
        let probe = OpeningProbe(), geometry = Geometry()
        store.openingNavigatorReadGate = { await probe.holdNavigator() }
        defer {
            store.openingNavigatorReadGate = nil
            probe.releaseNavigator()
        }
        var panel = ChatPanelView(messageStore: store) { _ in }
        panel.didPresentFeed = { ids in
            // Ignore the empty shell. Record every change of the actual
            // published IDs, including a transient full feed or later blank.
            guard !ids.isEmpty || !probe.publications.isEmpty else { return }
            if probe.publications.last != ids { probe.publications.append(ids) }
        }
        let view = panel
            .onPreferenceChange(ChatRowFrameKey.self) { geometry.frames = $0 }
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: database))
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

        let raw = (120..<150).flatMap { ["u\($0)", "a\($0)"] }
        let newestTen = Array(raw.suffix(20))
        let diagnostics = {
            self.tailDiagnostics(geometry: geometry, bridge: bridge, store: store)
                + " gate=\(probe.waiting) publications=\(probe.publications.map(\.count))"
        }
        // Observe the native clip before releasing the read, regardless of
        // host speed. Lazy row preferences alone do not prove visibility.
        try await waitForLayout(window, phase: "visible answer before navigator", diagnostics: diagnostics) {
            guard probe.waiting, store.loadedSessionID == chat.id,
                  let scroll = bridge.scrollView, scroll.window === window,
                  scroll.contentView.window === window, scroll.documentView?.window === window,
                  let row = geometry.frames["a149"], row.width > 0, row.height > 0 else { return false }
            let clip = bridge.snapshot(for: scroll)
            return clip.viewportHeight > 0 && row.maxY > clip.offsetY && row.minY < clip.offsetY + clip.viewportHeight
        }
        try #require(!store.passiveLocalNavigatorReady && store.presentedNavigatorIndex.isEmpty)
        try #require(!store.visibleUsesEagerFeedStack && store.windowStart == 240)
        try #require(store.messages.map(\.id) == raw)
        try #require(probe.publications == [newestTen])

        // Let the normal opening retries finish with the navigator still held.
        // Compare native positions across metadata delivery, including all
        // sampled layout passes after readiness, on this same document.
        try await settleTicks(window, count: 42)
        let scroll = try #require(bridge.scrollView)
        let document = try #require(scroll.documentView)
        let first = try #require(geometry.frames["a149"])
        let before = bridge.snapshot(for: scroll), pixel = 1 / bridge.scrollBackingScale
        try #require(probe.waiting && !store.passiveLocalNavigatorReady && store.presentedNavigatorIndex.isEmpty)
        try #require(scroll.window === window && document.isFlipped && atBottom(bridge))
        try #require(pixel.isFinite && pixel > 0 && before.maxOffsetY > pixel)
        try #require(first.maxY > before.offsetY && first.minY < before.offsetY + before.viewportHeight)
        let anchor = first.minY - before.offsetY
        probe.releaseNavigator()
        var readyTicks = 0
        let deadline = ContinuousClock.now + .seconds(5)
        while readyTicks < 16 && ContinuousClock.now < deadline {
            try await settleTicks(window, count: 1)
            let current = bridge.snapshot(for: scroll)
            let row = try #require(geometry.frames["a149"])
            try #require(bridge.scrollView === scroll && scroll.documentView === document && scroll.window === window)
            try #require(row.maxY > current.offsetY && row.minY < current.offsetY + current.viewportHeight)
            try #require(abs(current.offsetY - before.offsetY) < pixel)
            try #require(abs(row.minY - current.offsetY - anchor) < pixel)
            if store.passiveLocalNavigatorReady { readyTicks += 1 }
        }
        try #require(readyTicks == 16)
        #expect(store.presentedNavigatorIndex.map(\.id) == (0..<150).map { "u\($0)" })
        #expect(store.messages.map(\.id) == raw)
        #expect(probe.publications == [newestTen])
        #expect(atBottom(bridge) && !state.serverConnected)
        try OrdinaryNavigationTestIsolation.requireOpeningLog(log, sessionID: chat.id)

        // A real visit to a different chat must not reuse this lease. Coming
        // back to the resident tail needs its own pre-presentation authority.
        let firstVisit = store.partsHydrationVisitID
        var other = state.createStandaloneSession(title: "Other local visit")
        other.directory = ""
        state.upsertSession(other)
        state.selectedSession = other
        try await waitForLayout(window, phase: "other chat", diagnostics: diagnostics) {
            store.currentSessionID == other.id && store.loadedSessionID == other.id
        }
        probe.publications.removeAll()
        state.selectedSession = chat
        try await waitForLayout(window, phase: "return to cached chat", diagnostics: diagnostics) {
            store.currentSessionID == chat.id && store.passiveLocalNavigatorReady
                && geometry.frames["a149"] != nil && self.atBottom(bridge)
        }
        try await settleTicks(window, count: 16)
        #expect(store.partsHydrationVisitID != firstVisit)
        #expect(store.messages.map(\.id) == raw)
        #expect(probe.publications == [newestTen])
        #expect(atBottom(bridge) && !state.serverConnected)
    }
    #endif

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
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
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

    @Test("One physical pixel away preserves a mounted ordinary reader on new replies; exact bottom follows the next reply",
          .enabled(if: AppLog.scopedTestLogDestination != nil))
    func newRepliesDoNotPullTheReaderToTail() async throws {
        try #require(TestRunDetector.isRunningTests)
        let log = try #require(AppLog.scopedTestLogDestination, "Run with an explicit validated test scratch")
        _ = NSApplication.shared
        let defaults = TestDefaults("ordinary-native-tail-append")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = DatabaseManager.createInMemory()
        let database = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: database,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: database, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        try #require(db.isInMemory && !state.serverConnected && state.selectedWorkspace == nil)
        var chat = state.createStandaloneSession(title: "Native appended replies fixture")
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
        let diagnostics = {
            self.tailDiagnostics(geometry: geometry, bridge: bridge, store: store)
        }
        try await waitForLayout(window, phase: "fresh initial short-tail mount", diagnostics: diagnostics) {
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
        try await newRepliesKeepPhysicalReadingAnchor(store: store, db: db, chatID: chat.id,
            geometry: geometry, bridge: bridge, window: window, scroll: scroll, document: document,
            diagnostics: diagnostics)
        try OrdinaryNavigationTestIsolation.requireOpeningLog(log, sessionID: chat.id)
    }

    /// - Input: the same mounted ordinary local reader and synthetic in-memory chat.
    /// - Output: a new finished reply holds the one-pixel-away reading anchor;
    ///   a second new reply is actually followed only after explicit full return.
    /// - What: distinct local appends, not a send operation or an answer-height update.
    /// - Dependencies: normal MessageStore append, actual clip and row geometry.
    private func newRepliesKeepPhysicalReadingAnchor(store: MessageStore, db: DatabaseManager, chatID: String,
        geometry: Geometry, bridge: ChatScrollBridge, window: NSWindow, scroll: NSScrollView,
        document: NSView, diagnostics: () -> String) async throws {
        // The separate fresh mount has only a short saved last answer.
        // Require its actual last user row before testing new arrivals.
        let originalIDs = store.messages.map(\.id)
        let newestTen = (140..<150).flatMap { ["u\($0)", "a\($0)"] }
        try #require(Array(originalIDs.suffix(newestTen.count)) == newestTen)
        let bottom = bridge.currentSnapshot(), pixel = 1 / bridge.scrollBackingScale
        let anchor = try #require(geometry.frames["u149"])
        try #require(pixel.isFinite && pixel > 0 && bottom.maxOffsetY > pixel)
        try #require(anchor.maxY > bottom.offsetY + pixel && anchor.minY < bottom.offsetY + bottom.viewportHeight - pixel)

        move(bridge: bridge, scroll: scroll, target: bottom.maxOffsetY - pixel)
        let away = bridge.currentSnapshot()
        try #require(abs(away.maxOffsetY - away.offsetY - pixel) < pixel / 10)
        let anchorY = anchor.minY - away.offsetY
        let first = syntheticReply(id: "a149-late-1")
        store.append(first, to: chatID)
        try await waitForLayout(window, phase: "first new reply while one pixel away (oldMax=\(away.maxOffsetY))",
                                diagnostics: diagnostics) {
            bridge.currentSnapshot().maxOffsetY > away.maxOffsetY + 40
        }
        try await settleTicks(window, count: 16)
        let afterArrival = bridge.currentSnapshot()
        let retained = try #require(geometry.frames["u149"])
        #expect(bridge.scrollView === scroll && scroll.documentView === document)
        #expect(abs(afterArrival.offsetY - away.offsetY) < pixel)
        #expect(abs(retained.minY - afterArrival.offsetY - anchorY) < pixel)
        #expect(!store.isPinnedToBottom && !atBottom(bridge))
        #expect(store.messages.map(\.id) == originalIDs + [first.id])

        move(bridge: bridge, scroll: scroll, target: afterArrival.maxOffsetY)
        try await waitForLayout(window, phase: "return after first new reply", diagnostics: diagnostics) {
            store.isPinnedToBottom && atBottom(bridge)
        }
        try await settleTicks(window, count: 25)
        let resumed = bridge.currentSnapshot()
        let visibleFirst = try #require(geometry.frames[first.id])
        try #require(visibleFirst.maxY > resumed.offsetY && visibleFirst.minY < resumed.offsetY + resumed.viewportHeight)
        let second = syntheticReply(id: "a149-late-2")
        store.append(second, to: chatID)
        try await waitForLayout(window, phase: "second new reply at exact bottom (oldMax=\(resumed.maxOffsetY))",
                                diagnostics: diagnostics) {
            bridge.currentSnapshot().maxOffsetY > resumed.maxOffsetY + 40 && atBottom(bridge)
                && geometry.frames[second.id] != nil
        }
        try await settleTicks(window, count: 16)
        let final = bridge.currentSnapshot()
        let visibleSecond = try #require(geometry.frames[second.id])
        #expect(bridge.scrollView === scroll && scroll.documentView === document)
        #expect(store.isPinnedToBottom && atBottom(bridge))
        #expect(visibleSecond.maxY > final.offsetY && visibleSecond.minY < final.offsetY + final.viewportHeight)
        try verifyAppendedChains(store: store, db: db, chatID: chatID,
            originalIDs: originalIDs, newestTen: newestTen, additions: [first, second])
        print("P01 ordinary native new replies: pixel=\(pixel), reader delta=\(afterArrival.offsetY - away.offsetY), "
              + "anchor delta=\(retained.minY - afterArrival.offsetY - anchorY)")
    }

    /// - Input: a unique synthetic response ID.
    /// - Output: a finished text-only local row with enough prose for measurable native growth.
    /// - What: no tool, provider, task, or agent generation.
    /// - Dependencies: normal stored message data.
    private func syntheticReply(id: String) -> Message {
        let text = (0..<4).map { "Synthetic new reply \(id) paragraph \($0)." }.joined(separator: "\n\n")
        return Message(id: id, role: .assistant, content: text, parts: [.text(text)], isFinished: true)
    }

    /// - Input: captured before-append IDs and both distinct local replies.
    /// - Output: exact raw order and matching bounded SQLite newest-ten request chains.
    /// - What: preserves the whole final response chain; no claim that all raw rows are mounted.
    /// - Dependencies: the same synthetic chat's actual save path and bounded tail read.
    private func verifyAppendedChains(store: MessageStore, db: DatabaseManager, chatID: String,
        originalIDs: [String], newestTen: [String], additions: [Message]) throws {
        let appendedIDs = additions.map(\.id)
        let expected = newestTen + appendedIDs
        #expect(store.messages.map(\.id) == originalIDs + appendedIDs)
        #expect(Array(store.messages.suffix(expected.count).map(\.id)) == expected)
        #expect(store.messages.filter { $0.role == .user }.suffix(10).map(\.id) == (140..<150).map { "u\($0)" })
        let saved = try db.getMessageTail(sessionId: chatID, take: expected.count)
        #expect(saved.map(\.id) == expected)
        #expect(Array(saved.suffix(additions.count).map(\.content)) == additions.map(\.content))
        #expect(saved.suffix(additions.count).allSatisfy {
            $0.sessionId == chatID && $0.role == "assistant" && $0.isFinished
        })
        #expect(!store.hasUnsavedHistoryChanges)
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

    /// - Input: exact synthetic mounted reader's row preferences and bridge.
    /// - Output: bounded numeric/ID-only failure diagnostics.
    /// - What: no additional read, focus, scroll or provider operation.
    /// - Dependencies: the actual already observed fixture state.
    private func tailDiagnostics(geometry: Geometry, bridge: ChatScrollBridge, store: MessageStore) -> String {
        let sample = bridge.currentSnapshot()
        let selectedFrames = ["u149", "a149", "a149-late-1", "a149-late-2"].map { id in
            id + "=" + String(describing: geometry.frames[id])
        }
        return "offset=\(sample.offsetY) max=\(sample.maxOffsetY) viewport=\(sample.viewportHeight)"
            + " pinned=\(store.isPinnedToBottom) bottom=\(atBottom(bridge)) live=\(bridge.isLiveScrolling)"
            + " input=\(bridge.userScrollInputVersion) mounted=\(bridge.scrollView != nil)"
            + " raw=\(store.messages.count) last=\(store.messages.last?.id ?? "none")"
            + " frames=\(geometry.frames.count) " + selectedFrames.joined(separator: " ")
    }

    private func waitForLayout(_ window: NSWindow, phase: String, diagnostics: () -> String,
                               until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await settleTicks(window, count: 1)
        }
        if !condition() { print("P01 native tail wait failed [\(phase)]: " + diagnostics()) }
        try #require(condition(), "Tail fixture stage: \(phase)")
    }

    private func settleTicks(_ window: NSWindow, count: Int) async throws {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
    }
}
