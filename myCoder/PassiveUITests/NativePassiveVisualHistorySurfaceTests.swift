import AppKit
import SwiftUI
import Observation
import Testing
import SQLite
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Observable
fileprivate final class PassiveVisualHistoryEntryMountState {
    var isAvailable = false
    var openCount = 0
}

/// Real read-only source and mounted SwiftUI/native row markers, without a
/// user profile, active MessageStore, provider, command or canonical actions.
@MainActor
@Suite("Native bounded saved history preview", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveVisualHistorySurfaceTests {
    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct SurfaceMount: SwiftUI.View {
        let state: PassiveVisualHistoryBrowserState
        let scope: PassiveVisualHistoryScope

        var body: some SwiftUI.View {
            if let page = state.page {
                PassiveVisualHistoryPageSurface(rows: page.rows, scope: scope, language: .english)
                    .id(state.pageID)
            } else {
                Color.clear
            }
        }
    }

    @MainActor
    private struct EntryMount: SwiftUI.View {
        let state: PassiveVisualHistoryEntryMountState

        var body: some SwiftUI.View {
            ScrollViewReader { _ in
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(0..<80, id: \.self) { index in
                            Text(verbatim: "Synthetic row \(index)")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 36)
                                .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .modifier(PassiveVisualHistoryEntryOverlay(
                isAvailable: state.isAvailable, language: .english,
                onOpen: { state.openCount += 1 }))
        }
    }

    @Test("History entry availability leaves the same native viewport exactly one physical pixel above bottom")
    func entryOverlayPreservesNativeViewport() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let state = PassiveVisualHistoryEntryMountState()
        let host = NSHostingView(rootView: EntryMount(state: state))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 280)
        let window = FixtureWindow(contentRect: NSRect(x: -18000, y: -18000, width: 420, height: 280),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let deadline = ContinuousClock.now + .seconds(4)
        while findScrollView(host)?.documentView == nil, ContinuousClock.now < deadline {
            try await layoutTick(host: host, window: window)
        }
        for _ in 0..<5 { try await layoutTick(host: host, window: window) }

        let scroll = try #require(findScrollView(host))
        let clip = scroll.contentView
        let document = try #require(scroll.documentView)
        let scale = max(1, window.backingScaleFactor)
        let maximum = max(0, document.frame.height - clip.bounds.height)
        try #require(maximum > 1 / scale)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: maximum - 1 / scale))
        scroll.reflectScrolledClipView(clip)
        for _ in 0..<5 { try await layoutTick(host: host, window: window) }
        let before = clip.bounds
        let scrollSize = scroll.frame.size
        let initialRemaining = maximum - before.minY
        let initialPixels = initialRemaining * scale
        try #require(abs(initialPixels - 1) < 0.01)

        for available in [true, false] {
            state.isAvailable = available
            for _ in 0..<5 { try await layoutTick(host: host, window: window) }
            #expect(findScrollView(host) === scroll)
            #expect(scroll.contentView === clip)
            #expect(scroll.documentView === document)
            #expect(scroll.frame.size == scrollSize)
            #expect(clip.bounds == before)
            let remaining = document.frame.height - clip.bounds.height - clip.bounds.minY
            let pixels = remaining * scale
            #expect(abs(pixels - 1) < 0.01)
            #expect(state.openCount == 0)
        }
    }

    @Test("Actual >60-row saved request chain mounts exact owned visual identities over bounded explicit pages")
    func boundedMountedHistoryAcrossPages() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try makeFixture()
        let state = PassiveVisualHistoryBrowserState()
        await state.open(fixture.request, isCurrent: { true })
        let opening = try #require(state.opening)
        let tail = try #require(state.page)
        #expect(opening.interval.rowCount == fixture.expected.count && opening.interval.userAnchors.count == 10)
        #expect(tail.rows.count == 60 && tail.rows.map { Data($0.messageID.utf8) }
                    == fixture.expected.suffix(60).map { Data($0.utf8) })
        let pending = try #require(tail.rows.last)
        #expect(pending.messageID == "answer-11-79" && pending.visibleText == "Saved visible part")
        #expect(pending.needsMaterialization && !pending.persistedIsFinished)
        let initialPageID = state.pageID

        let host = NSHostingView(rootView: SurfaceMount(state: state, scope: fixture.request.scope))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 360)
        let window = FixtureWindow(contentRect: NSRect(x: -18000, y: -18000, width: 500, height: 360),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            state.cancel()
            fixture.request.leave()
        }

        try await waitForMountedPage(host: host, window: window, page: tail, scope: fixture.request.scope)
        // Native movement inside the explicit preview is not an automatic
        // history read or a command to the ordinary chat's scroll bridge.
        let scroll = try #require(findScrollView(host))
        let clip = scroll.contentView
        let document = try #require(scroll.documentView)
        let maximum = max(0, document.frame.height - clip.bounds.height)
        let scale = max(1, window.backingScaleFactor)
        try #require(maximum > 1 / scale)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: maximum - 1 / scale))
        scroll.reflectScrolledClipView(clip)
        for _ in 0..<5 { try await layoutTick(host: host, window: window) }
        #expect(state.pageID == initialPageID && state.page?.rows.map(\.messageID) == tail.rows.map(\.messageID))

        // Explicit action only: the next page replaces rather than accumulates
        // the 60 earlier rendered records. Ordinary chat rows never change.
        await state.navigate(older: true, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        let earlier = try #require(state.page)
        #expect(state.pageID != initialPageID)
        #expect(earlier.rows.count == fixture.expected.count - tail.rows.count)
        #expect((earlier.rows + tail.rows).map { Data($0.messageID.utf8) }
                    == fixture.expected.map { Data($0.utf8) })
        #expect(Set((earlier.rows + tail.rows).map { Data($0.messageID.utf8) }).count == fixture.expected.count)
        let earlierAlias = try #require(earlier.rows.last?.messageID)
        let laterAlias = try #require(tail.rows.first?.messageID)
        #expect(earlierAlias == laterAlias && !earlierAlias.utf8.elementsEqual(laterAlias.utf8))
        try await waitForMountedPage(host: host, window: window, page: earlier, scope: fixture.request.scope)

        await state.navigate(older: false, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        let reopenedTail = try #require(state.page)
        #expect(reopenedTail.rows.map { Data($0.messageID.utf8) } == tail.rows.map { Data($0.messageID.utf8) })
        try await waitForMountedPage(host: host, window: window, page: reopenedTail, scope: fixture.request.scope)
        #expect(try fixture.database.getMessagesBySession(sessionId: fixture.request.scope.owner.chatID).map(\.id)
                    == fixture.allIDs)
    }

    @Test("A stale visual selection and delivery cannot publish a page")
    func staleSelectionFailsClosed() async throws {
        let fixture = try makeFixture()
        let state = PassiveVisualHistoryBrowserState()
        var checks = 0
        await state.open(fixture.request, isCurrent: {
            checks += 1
            return checks == 1
        })
        #expect(state.page == nil && state.opening == nil && state.phase == .unavailable)

        await state.open(fixture.request, isCurrent: { true })
        #expect(state.page != nil)
        let old = fixture.request.scope
        let foreign = PassiveVisualHistoryScope(
            owner: .init(windowID: old.owner.windowID, chatID: "foreign", displayGeneration: UUID()),
            projectRoot: old.projectRoot, sessionDirectory: old.sessionDirectory,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        _ = fixture.request.holder.select(scope: foreign, sceneID: old.owner.windowID, bridge: fixture.request.bridge)
        _ = fixture.request.holder.select(scope: old, sceneID: old.owner.windowID, bridge: fixture.request.bridge)
        #expect(!fixture.request.selectionIsCurrent())
        await state.navigate(older: true, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.page == nil && state.opening == nil && state.phase == .unavailable)
        #expect(try fixture.database.getMessagesBySession(sessionId: old.owner.chatID).map(\.id) == fixture.allIDs)
    }

    @Test("Write after detached page read revokes publication even with the same selected scene")
    func writeEpochRecheckedAtDelivery() async throws {
        let fixture = try makeFixture()
        let sql = try #require(fixture.database.db)
        try sql.execute("PRAGMA query_only = OFF")
        let state = PassiveVisualHistoryBrowserState()
        var checks = 0
        var wrote = false
        await state.open(fixture.request, isCurrent: {
            checks += 1
            if checks == 3 {
                // Deliberate external synthetic store write immediately before
                // MainActor publication. The browser itself makes no write.
                do {
                    try fixture.database.insertMessage(id: "late-external", sessionId: fixture.request.scope.owner.chatID,
                                                       role: "assistant", content: "new stored row")
                    wrote = true
                } catch {
                    Issue.record("Synthetic external write failed: \(error)")
                }
            }
            return true
        })
        #expect(wrote && fixture.request.selectionIsCurrent())
        #expect(state.opening == nil && state.page == nil && state.phase == .unavailable)
        try sql.execute("PRAGMA query_only = ON")
        let retry = try #require(state.retryPermit(fixture.request, isCurrent: { true }))

        // A source with the same scene/bridge and selection is still the
        // wrong object; a different live scene is wrong even with the same chat.
        let otherSource = PassiveVisualHistorySource(sceneID: fixture.request.scope.owner.windowID,
                                                      bridge: fixture.request.bridge)
        let wrongSource = PassiveVisualHistoryRequest(holder: fixture.request.holder,
            selection: fixture.request.selection, source: otherSource, bridge: fixture.request.bridge, language: .english)
        #expect(wrongSource.selectionIsCurrent())
        #expect(state.retryPermit(wrongSource, isCurrent: { true }) == nil)
        await state.retry(retry, request: wrongSource, isCurrent: { true })
        #expect(state.phase == .unavailable && state.page == nil)

        let scope = fixture.request.scope
        let otherScope = PassiveVisualHistoryScope(
            owner: .init(windowID: UUID(), chatID: scope.owner.chatID, displayGeneration: UUID()),
            projectRoot: scope.projectRoot, sessionDirectory: scope.sessionDirectory,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        let otherHolder = WorkspacePassiveVisualHistoryPresentation(ownerID: otherScope.owner.windowID,
                                                                     bridge: fixture.request.bridge)
        let other = try #require(otherHolder.select(scope: otherScope, sceneID: otherScope.owner.windowID,
                                                    bridge: fixture.request.bridge))
        let bound = try #require(otherHolder.source(sceneID: otherScope.owner.windowID, bridge: fixture.request.bridge))
        let otherScene = PassiveVisualHistoryRequest(holder: otherHolder, selection: other, source: bound,
                                                      bridge: fixture.request.bridge, language: .english)
        #expect(otherScene.selectionIsCurrent())
        #expect(state.retryPermit(otherScene, isCurrent: { true }) == nil)
        await state.retry(retry, request: otherScene, isCurrent: { true })
        await state.retry(retry, request: fixture.request, isCurrent: { false })
        #expect(state.phase == .unavailable && state.page == nil)
        #expect(state.retryPermit(fixture.request, isCurrent: { false }) == nil)

        // Current exact Retry opens the new persisted stamp, not the old page.
        await state.retry(retry, request: fixture.request, isCurrent: { true })
        let fresh = try #require(state.page)
        #expect(state.phase == .ready && fresh.rows.last?.messageID == "late-external")
        #expect(state.retryPermit(fixture.request, isCurrent: { true }) == nil)
        let pageID = state.pageID
        await state.retry(retry, request: fixture.request, isCurrent: { true })
        #expect(state.pageID == pageID && state.page?.rows.last?.messageID == "late-external")
    }

    @Test("A genuine empty saved interval is not published after an external write")
    func emptyIntervalRequiresCurrentWriteStamp() async throws {
        let fixture = try makeFixture()
        let sql = try #require(fixture.database.db)
        try sql.execute("PRAGMA query_only = OFF")
        let old = fixture.request.scope
        let chat = "empty-history"
        try fixture.database.insertSession(id: chat, projectId: "synthetic", title: "Empty", directory: old.sessionDirectory)
        let scope = PassiveVisualHistoryScope(
            owner: .init(windowID: old.owner.windowID, chatID: chat, displayGeneration: UUID()),
            projectRoot: old.projectRoot, sessionDirectory: old.sessionDirectory,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        let selection = try #require(fixture.request.holder.select(scope: scope, sceneID: old.owner.windowID,
                                                                   bridge: fixture.request.bridge))
        let request = PassiveVisualHistoryRequest(holder: fixture.request.holder, selection: selection,
                                                  source: fixture.request.source, bridge: fixture.request.bridge,
                                                  language: .english)
        let state = PassiveVisualHistoryBrowserState()
        await state.open(request, isCurrent: { true })
        #expect(state.phase == .empty && state.page == nil)
        var checks = 0
        var wrote = false
        await state.open(request, isCurrent: {
            checks += 1
            if checks == 2 {
                // Simulate an independent write after the actual detached
                // metadata-only empty opening, before its publication.
                do {
                    try fixture.database.insertMessage(id: "first-external", sessionId: chat,
                                                       role: "user", content: "new saved request")
                    wrote = true
                } catch {
                    Issue.record("Synthetic external write failed: \(error)")
                }
            }
            return true
        })
        #expect(wrote && request.selectionIsCurrent())
        #expect(state.phase == .unavailable && state.page == nil)
    }

    private func makeFixture() throws -> (database: DatabaseManager, request: PassiveVisualHistoryRequest,
                                          expected: [String], allIDs: [String]) {
        let database = DatabaseManager.createInMemory()
        let sql = try #require(database.db)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-visual-\(UUID())")
        let root = directory.path
        let chat = "synthetic-chat"
        try database.insertProject(id: "synthetic", name: "Synthetic history", path: root)
        try database.insertSession(id: chat, projectId: "synthetic", title: "Saved", directory: root)
        try database.insertSession(id: "foreign", projectId: "synthetic", title: "Foreign", directory: root)
        var groups: [[String]] = []
        for index in 0..<12 {
            let userID = "request-\(index)"
            try database.insertMessage(id: userID, sessionId: chat, role: "user", content: "Question \(index)")
            var group = [userID]
            for reply in 0..<(index == 11 ? 80 : 2) {
                let id: String
                if index == 11, reply == 19 {
                    id = "alias-\u{00E9}"
                } else if index == 11, reply == 20 {
                    id = "alias-e\u{0301}"
                } else {
                    id = "answer-\(index)-\(reply)"
                }
                try database.insertMessage(id: id, sessionId: chat, role: "assistant", content: "Fictional answer \(reply)",
                                           isFinished: !(index == 11 && reply == 79))
                group.append(id)
            }
            groups.append(group)
            try database.insertMessage(id: "foreign-\(index)", sessionId: "foreign", role: "assistant",
                                       content: "Not part of this chat")
        }
        try database.insertMessagePart(id: "preview-part", messageId: "answer-11-79", type: "text",
                                       content: "Saved visible part", sequenceOrder: 0)
        try database.insertMessagePart(id: "preview-image", messageId: "answer-11-79", type: "image",
                                       content: "unloaded preview image", sequenceOrder: 1)
        try sql.execute("UPDATE messages SET created_at = 42")
        let allIDs = try database.getMessagesBySession(sessionId: chat).map(\.id)
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
        try sql.execute("PRAGMA query_only = ON")
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root, sessionDirectory: root,
                                             hydrationVisitID: UUID(), sourceRevision: UUID())
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: owner.windowID, bridge: bridge)
        let source = try #require(holder.source(sceneID: owner.windowID, bridge: bridge))
        let selection = try #require(holder.select(scope: scope, sceneID: owner.windowID, bridge: bridge))
        let request = PassiveVisualHistoryRequest(holder: holder, selection: selection, source: source,
                                                  bridge: bridge, language: .english)
        return (database, request, Array(groups.suffix(10).joined()), allIDs)
    }

    private func waitForMountedPage(host: NSView, window: NSWindow, page: PassiveVisualHistoryPage,
                                    scope: PassiveVisualHistoryScope) async throws {
        let expected = page.rows.map {
            PassiveVisualHistoryMountedRowIdentity(scope: scope, index: $0.index, messageID: Data($0.messageID.utf8))
        }
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            let mounted = markerIdentities(host, window: window)
            if !mounted.isEmpty, mounted.allSatisfy({ expected.contains($0) }) {
                #expect(Set(mounted.map(\.index)).count == mounted.count)
                return
            }
            try await layoutTick(host: host, window: window)
        }
        Issue.record("Actual native row identities did not match the selected bounded page")
    }

    private func markerIdentities(_ view: NSView, window: NSWindow) -> [PassiveVisualHistoryMountedRowIdentity] {
        var found: [PassiveVisualHistoryMountedRowIdentity] = []
        if let marker = view as? NativePassiveVisualHistoryRowMarkerView, marker.window === window,
           let identity = marker.identity, let scroll = marker.enclosingScrollView,
           let document = scroll.documentView, marker.isDescendant(of: document),
           !marker.isHiddenOrHasHiddenAncestor {
            let visible = marker.convert(marker.bounds, to: scroll.contentView).intersection(scroll.contentView.bounds)
            if visible.width > 0, visible.height > 0 {
                found.append(identity)
            }
        }
        for child in view.subviews {
            found.append(contentsOf: markerIdentities(child, window: window))
        }
        return found
    }

    private func findScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findScrollView(child) { return scroll }
        }
        return nil
    }

    private func layoutTick(host: NSView, window: NSWindow) async throws {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(8))
    }
}
