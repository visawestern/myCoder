import AppKit
import Foundation
import Observation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// The real feed builder must give an inline-only row its own native marker
/// without asking the canonical owned-text publication to admit that row.
@MainActor
private struct InlineOwnedTextRoutingLeaf: SwiftUI.View, Equatable {
    let text: String
    let root: String
    let rendersText: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.root.utf8.elementsEqual(rhs.root.utf8)
            && lhs.rendersText == rhs.rendersText
    }

    var body: some SwiftUI.View {
        if rendersText {
            SelectableMarkdownTextView(text: text, fontSize: 14, textColor: .black,
                projectRoot: root, isLightInterface: true,
                appearance: PassiveRenderAppearance(theme: .paper, language: .english))
                .frame(width: 360, height: 30, alignment: .leading)
        } else {
            // Fixture-only real representable teardown, preserving its row identity
            // and height; no production placeholder/body retirement is claimed.
            Color.clear.frame(width: 360, height: 30)
        }
    }
}

@MainActor @Observable
private final class InlineOwnedTextPruneFixture {
    var rendersEarlierAnswer = true
}

@MainActor
private struct InlineOwnedTextRoutingContent: SwiftUI.View {
    let inline: OrdinaryInlineRows
    let publication: PassiveLazyPrependRuntime.Publication
    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let services: AppUIServices
    let lease: PassiveTextPoolSceneLease
    let pruneFixture: InlineOwnedTextPruneFixture

    var body: some SwiftUI.View {
        let scope = publication.scope, show = pruneFixture.rendersEarlierAnswer
        ScrollView {
            PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: 360,
                capture: .init(chatID: scope.owner.chatID, projectRoot: scope.projectRoot),
                boundOwner: nil, lazyOwnerStamp: publication.stamp,
                loadingIndicator: { EmptyView() }, rows: {
                    PassiveChatFeedSurface.makeRows(feed: inline.feed, frameStamp: nil,
                        lazyPrepend: (registry: runtime.registry, stamp: publication.stamp), inline: inline,
                        confirmedChatID: { scope.owner.chatID }, separator: { _ in EmptyView() },
                        row: { message, _ in
                            InlineOwnedTextRoutingLeaf(text: message.content, root: scope.projectRoot,
                                rendersText: show || message.id != "older-answer")
                        })
                })
                .background(PassiveChatRemountMarker(ledger: ledger, scope: .init(
                    sceneID: scope.owner.windowID, chatID: scope.owner.chatID, projectRoot: scope.projectRoot))
                    .allowsHitTesting(false).accessibilityHidden(true))
        }
        .chatScrollSpaceReporter()
        .environment(services)
        .environment(\.passiveTextPoolOwnerID, lease.ownerID)
        .environment(\.passiveTextPoolReturnAuthorization, lease.returnAuthorization)
        .environment(\.interfaceFontScale, 1)
        .environment(\.codeDisplaySettings, CodeDisplaySettings())
        .environment(\.colorScheme, .light)
    }
}

private final class InlineOwnedTextRoutingWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Native inline text versus canonical owned-text routing", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveInlineOwnedTextRoutingTests {
    @Test("The real joined lazy feed renders persisted prefix glyphs and keeps canonical owned child authority")
    func inlinePrefixUsesDirectText() async throws {
        try await runFixture(prune: false)
    }

    @Test("A genuine detached earlier direct leaf is prunable while its live sibling and page stay intact")
    func genuinelyDetachedInlineCache() async throws {
        try await runFixture(prune: true)
    }

    private func runFixture(prune: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let services = AppUIServices()
        let lease = services.textViewPool.createSceneLease()
        let root = URL(fileURLWithPath: "/synthetic/inline-owned-text-\(UUID())")
        let chat = "inline-owned-text"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        try db.insertProject(id: "project", name: "Fixture", path: root.path)
        try db.insertSession(id: chat, projectId: "project", title: "Fixture", directory: root.path)
        try db.insertMessage(id: "older-user", sessionId: chat, role: "user", content: "Stored earlier question")
        try db.insertMessage(id: "older-answer", sessionId: chat, role: "assistant", content: "Stored earlier answer")
        try db.insertMessage(id: "prefix-user", sessionId: chat, role: "user", content: "Stored prefix question")
        try db.insertMessage(id: "prefix-answer", sessionId: chat, role: "assistant", content: "Stored prefix answer")
        for index in 0..<60 {
            let user = index <= 16 && index.isMultiple(of: 2)
            try db.insertMessage(id: "resident-\(index)", sessionId: chat, role: user ? "user" : "assistant",
                                 content: "Stored resident answer \(index)")
        }
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = rowid")
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let raw = bridge.loadMessageTail(sessionId: chat, take: 60)
        try #require(raw.count == 60 && raw.first?.id == "resident-0")
        let owner = ChatTurnDisplayPolicy.Owner(windowID: lease.ownerID, chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let publication = try #require(runtime.stageBody(
            scope: .init(owner: owner, projectRoot: root.path, hydrationVisitID: scope.hydrationVisitID),
            sourceRevision: scope.sourceRevision, rawIDs: raw.map(\.id),
            displayedIDs: canonical.messages.map(\.id), ledger: ledger))
        let source = PassiveVisualHistorySource(sceneID: lease.ownerID, bridge: bridge)
        let opening = try #require(try source.open(scope: scope))
        #expect(opening.interval.rowCount == 62)
        let adjacent = try #require(try source.readAdjacentPrefix(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(raw), residentWindowStart: 4, rowLimit: 2))
        let rows = adjacent.page.rows
        try #require(rows.map(\.messageID) == ["prefix-user", "prefix-answer"])
        // The two native marker namespaces are deliberately distinct, even
        // though the persisted prefix and resident rows share this one chat.
        let latest = PassiveInlineHistoryPresentation.initial(.init(id: UUID(), scope: scope,
            nativeStamp: publication.stamp, rows: rows, logicalRowCount: 62, unreadPrefixCount: 0))
        let first = try #require(rows.first?.receipt)
        let earlier = try #require(try source.readEarlierInlinePage(opening: opening, currentScope: scope,
                                                                   before: first, count: 2))
        try #require(earlier.rows.map(\.messageID) == ["older-user", "older-answer"]
            && earlier.rows.map(\.index) == [-2, -1])
        let page = try #require(latest.prepending(.init(id: UUID(), scope: scope,
            nativeStamp: publication.stamp, rows: earlier.rows, logicalRowCount: 62, unreadPrefixCount: 0)))
        let previewRegistry = PassiveLazyRowRegistry()
        previewRegistry.enter(stamp: page.previewStamp)
        previewRegistry.inlineText.record(page: page)
        let prefix = try page.rows.map { row in
            Message(id: row.messageID, role: row.role, content: try #require(row.visibleText),
                    isFinished: row.persistedIsFinished, timestamp: row.timestamp)
        }
        let markers = Dictionary(uniqueKeysWithValues: page.entries.map { ($0.row.messageID, $0) })
        let feed = ChatFeedRenderLogic.snapshot(from: prefix + raw)
        try #require(feed.messages.count == 64)
        let inline = OrdinaryInlineRows(feed: feed, markers: markers, stamp: page.previewStamp,
                                       registry: previewRegistry, hydration: nil)
        let pruneFixture = InlineOwnedTextPruneFixture()
        let content = InlineOwnedTextRoutingContent(inline: inline, publication: publication,
            runtime: runtime, ledger: ledger, services: services, lease: lease, pruneFixture: pruneFixture)
        let frame = NSRect(x: -20_000, y: -20_000, width: 640, height: 360)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = InlineOwnedTextRoutingWindow(contentRect: frame, styleMask: [.borderless],
                                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            runtime.suspend()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await verifyNativeLeaves(window: window, host: host, runtime: runtime, ledger: ledger, page: page,
            publication: publication, previewRegistry: previewRegistry, lease: lease, checkTextUse: !prune)
        if prune {
            try await verifyNativeDetachedCache(window: window, host: host, fixture: pruneFixture, page: page,
                registry: previewRegistry, pool: services.textViewPool, lease: lease, decoded: prefix)
        }
        #expect(bridge.messageCount(sessionId: chat) == 64)
        #expect(publication.rawIDs == raw.map(\.id))
    }

    private func verifyNativeLeaves(window: NSWindow, host: NSView,
        runtime: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger, page: PassiveInlineHistoryPresentation,
        publication: PassiveLazyPrependRuntime.Publication, previewRegistry: PassiveLazyRowRegistry,
        lease: PassiveTextPoolSceneLease, checkTextUse: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        let entry = try #require(page.entries.first { $0.row.messageID == "prefix-answer" })
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let leaves = textViews(in: host)
            if let older = leaves.first(where: { $0.renderPoolRowReceipt?.messageID == "older-answer" }),
               let prefix = leaves.first(where: { $0.renderPoolRowReceipt?.messageID == "prefix-answer" }),
               let resident = leaves.first(where: { $0.renderPoolRowReceipt?.messageID == "resident-0" }),
               glyphVisible(older, text: "Stored earlier answer", window: window),
               glyphVisible(prefix, text: "Stored prefix answer", window: window),
               glyphVisible(resident, text: "Stored resident answer 0", window: window),
               let old = previewRegistry.sample(rowID: entry.nativeID, stamp: page.previewStamp, ledger: ledger),
               let current = runtime.registry.sample(rowID: "resident-0", stamp: publication.stamp, ledger: ledger) {
                #expect(!(prefix.superview is PassiveOwnedMarkdownTextHost))
                #expect(resident.superview is PassiveOwnedMarkdownTextHost)
                #expect(prefix.enclosingScrollView === resident.enclosingScrollView)
                #expect(prefix.renderPoolReturnAuthorization?.ownerID == lease.ownerID)
                #expect(resident.renderPoolReturnAuthorization?.ownerID == lease.ownerID)
                #expect(old.mapping == current.mapping && old.lease == current.lease)
                #expect(runtime.registry.sample(rowID: entry.row.messageID, stamp: publication.stamp, ledger: ledger) == nil)
                if checkTextUse {
                    try verifyInlineIdleUse(page: page, registry: previewRegistry, older: older,
                                            retained: prefix, canonical: resident)
                }
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let actual = textViews(in: host).compactMap { $0.renderPoolRowReceipt?.messageID }
        Issue.record("Actual inline and canonical glyphs/marker receipts did not become visible; mounted=\(actual)")
    }

    /// The actual direct leaf is registered by the production representable,
    /// not by a fake test receipt. Native selection must veto removal; retained
    /// and canonical leaves remain independent. No native trim or ack is forged.
    private func verifyInlineIdleUse(page: PassiveInlineHistoryPresentation, registry: PassiveLazyRowRegistry,
                                     older: PathClickTextView, retained: PathClickTextView,
                                     canonical: PathClickTextView) throws {
        let scope = registry.inlineText, scroll = try #require(older.enclosingScrollView)
        let ids = ["older-user", "older-answer"]
        func permits() -> Bool { scope.permitsIdleRemoval(page: page, removedIDs: ids, scroll: scroll) }
        try #require(permits())
        older.setSelectedRange(NSRange(location: 1, length: 3))
        try #require(older.selectedRange().length == 3)
        #expect(!permits())
        older.setSelectedRange(NSRange(location: 0, length: 0))
        retained.setSelectedRange(NSRange(location: 1, length: 3))
        canonical.setSelectedRange(NSRange(location: 1, length: 3))
        try #require(retained.selectedRange().length == 3 && canonical.selectedRange().length == 3)
        #expect(permits())
        let window = try #require(scroll.window)
        try #require(window.makeFirstResponder(older) && window.firstResponder === older)
        older.setSelectedRange(NSRange(location: 0, length: 0))
        try #require(older.selectedRange().length == 0)
        #expect(!permits())
        try #require(window.makeFirstResponder(retained) && window.firstResponder === retained)
        #expect(permits())
        older.isEditable = true
        older.setMarkedText("compose", selectedRange: NSRange(location: 7, length: 0),
                            replacementRange: NSRange(location: 0, length: 0))
        try #require(older.hasMarkedText() && older.selectedRange().length == 0
            && window.firstResponder !== older)
        #expect(!permits())
        older.unmarkText()
        older.isEditable = false
        older.setSelectedRange(NSRange(location: 0, length: 0))
        retained.setSelectedRange(NSRange(location: 1, length: 3))
        canonical.setSelectedRange(NSRange(location: 1, length: 3))
        try #require(retained.selectedRange().length == 3 && canonical.selectedRange().length == 3)
        #expect(permits())
        #expect(!scope.permitsIdleRemoval(page: page, removedIDs: ids + ["prefix-user"], scroll: scroll))
        let originalOwner = older.renderPoolOwnerID
        older.renderPoolOwnerID = UUID()
        #expect(!permits())
        older.renderPoolOwnerID = originalOwner
        #expect(permits())
        // Logical replacement alone never authorizes native release of an old
        // live direct leaf. Rollback restores exact same keys, not synthetic ownership.
        let next = PassiveInlineHistoryPresentation(id: UUID(), scope: page.scope,
            nativeStamp: page.nativeStamp, previewStamp: page.previewStamp, logicalRowCount: page.logicalRowCount,
            unreadPrefixCount: 0, contentAuthorized: true, entries: Array(page.entries.dropFirst(2)))
        scope.record(page: next)
        #expect(!permits())
        #expect(!scope.permitsAcknowledgedRemoval(old: page, new: next, removedIDs: ids, scroll: scroll))
        scope.record(page: page)
        #expect(permits())
        #expect(retained.selectedRange().length == 3 && canonical.selectedRange().length == 3)
    }

    /// An actual SwiftUI representable update removes only one direct native
    /// text fragment. The typed source page/row list is deliberately unchanged.
    private func verifyNativeDetachedCache(window: NSWindow, host: NSView, fixture: InlineOwnedTextPruneFixture,
                                           page: PassiveInlineHistoryPresentation, registry: PassiveLazyRowRegistry,
                                           pool: RenderedTextViewPool, lease: PassiveTextPoolSceneLease,
                                           decoded: [Message]) async throws {
        let scroll = try #require(textViews(in: host).first {
            $0.renderPoolRowReceipt?.messageID == "older-answer"
        }?.enclosingScrollView)
        let ids = ["older-answer", "older-user"], scope = registry.inlineText
        let row = PassiveTextPoolRowReceipt(display: page.scope.owner, messageID: ids[0])
        let stableKeys = page.entries.map(\.key)
        let scene = WorkspaceRenderedRowsPresentation(ownerID: page.scope.owner.windowID)
        let pair = RenderedMessageKey(sessionID: page.scope.owner.chatID, pairIndex: 0)
        let images = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        for id in ids {
            let message = try #require(decoded.first { $0.id.utf8.elementsEqual(id.utf8) })
            _ = scene.row(for: message, at: pair, projectRoot: page.scope.projectRoot, imagePaths: images)
        }
        let before = scene.store.occupancy(sessionID: page.scope.owner.chatID)
        try #require(before.rows == 2
            && scene.store.record(for: pair)?.rows[RenderedCacheID(ids[0])] != nil
            && scene.store.record(for: pair)?.rows[RenderedCacheID(ids[1])] != nil)
        #expect(scope.permittedIdleDetachedCacheIDs(page: page, targetIDs: ids, scroll: scroll).isEmpty)
        #expect(pool.occupancy(receipt: row) == 0)
        fixture.rendersEarlierAnswer = false
        let deadline = ContinuousClock.now + .seconds(4)
        var permitted: [String] = []
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            permitted = scope.permittedIdleDetachedCacheIDs(page: page, targetIDs: ids, scroll: scroll)
            if permitted == ["older-answer"], pool.occupancy(receipt: row) > 0 { break }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(permitted == ["older-answer"] && pool.occupancy(receipt: row) == 1)
        try #require(textViews(in: host).contains {
            $0.renderPoolRowReceipt?.messageID == "older-user" && $0.window === window
        })
        #expect(scope.permittedIdleDetachedCacheIDs(page: page, targetIDs: ["prefix-answer"], scroll: scroll).isEmpty)
        #expect(scope.permittedIdleDetachedCacheIDs(page: page, targetIDs: ids + ["older-user"], scroll: scroll).isEmpty)
        let detached = pool.releaseDetachedRows(display: page.scope.owner, authorizedMessageIDs: Set(permitted),
            returnedAtOrBefore: ContinuousClock.now, authorization: lease.returnAuthorization,
            requireMatchingSceneLease: true, requireRepresentableReturn: true)
        #expect(detached.releasedViewCount == 1 && detached.scopedRows == [row])
        let derived = scene.releaseDetachedRows(detached, expectedOwner: page.scope.owner, pool: pool,
            authorization: lease.returnAuthorization, requireNoLiveTextSibling: true)
        let after = scene.store.occupancy(sessionID: page.scope.owner.chatID)
        #expect(derived == 1 && before.rows == 2 && after.rows == 1)
        #expect(after.displayTextUTF8Bytes < before.displayTextUTF8Bytes)
        #expect(scene.store.record(for: pair)?.rows[RenderedCacheID(ids[0])] == nil)
        #expect(scene.store.record(for: pair)?.rows[RenderedCacheID(ids[1])] != nil)
        #expect(scene.releaseDetachedRows(detached, expectedOwner: page.scope.owner, pool: pool,
            authorization: lease.returnAuthorization, requireNoLiveTextSibling: true) == 0)
        #expect(pool.occupancy(receipt: row) == 0)
        #expect(page.entries.map(\.key) == stableKeys && page.geometryRowCount == 4)
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func glyphVisible(_ view: PathClickTextView, text: String, window: NSWindow) -> Bool {
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor,
              let storage = view.textStorage, storage.string == text, storage.length > 0,
              let container = view.textContainer, let layout = view.layoutManager,
              let clip = view.enclosingScrollView?.contentView else { return false }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: storage.length),
                                      actualCharacterRange: nil)
        guard glyphs.length > 0 else { return false }
        let origin = view.textContainerOrigin
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        let native = view.convert(rect, to: clip)
        return positive(rect.intersection(view.visibleRect)) && positive(native.intersection(clip.bounds))
    }

    private func positive(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
            && !rect.isNull && rect.width > 0 && rect.height > 0
    }
}
