import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// The real feed builder must give an inline-only row its own native marker
/// without asking the canonical owned-text publication to admit that row.
@MainActor
private struct InlineOwnedTextRoutingLeaf: View, Equatable {
    let text: String
    let root: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.root.utf8.elementsEqual(rhs.root.utf8)
    }

    var body: some View {
        SelectableMarkdownTextView(text: text, fontSize: 14, textColor: .black,
            projectRoot: root, isLightInterface: true,
            appearance: PassiveRenderAppearance(theme: .paper, language: .english))
            .frame(width: 360, height: 30, alignment: .leading)
    }
}

@MainActor
private struct InlineOwnedTextRoutingContent: View {
    let inline: OrdinaryInlineRows
    let publication: PassiveLazyPrependRuntime.Publication
    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let services: AppUIServices
    let lease: PassiveTextPoolSceneLease

    var body: some View {
        let scope = publication.scope
        ScrollView {
            PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: 360,
                capture: .init(chatID: scope.owner.chatID, projectRoot: scope.projectRoot),
                boundOwner: nil, lazyOwnerStamp: publication.stamp,
                loadingIndicator: { EmptyView() }, rows: {
                    PassiveChatFeedSurface.makeRows(feed: inline.feed, frameStamp: nil,
                        lazyPrepend: (registry: runtime.registry, stamp: publication.stamp), inline: inline,
                        confirmedChatID: { scope.owner.chatID }, separator: { _ in EmptyView() },
                        row: { message, _ in
                            InlineOwnedTextRoutingLeaf(text: message.content, root: scope.projectRoot)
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
        try db.insertMessage(id: "prefix-user", sessionId: chat, role: "user", content: "Stored prefix question")
        try db.insertMessage(id: "prefix-answer", sessionId: chat, role: "assistant", content: "Stored prefix answer")
        for index in 0..<60 {
            try db.insertMessage(id: "resident-\(index)", sessionId: chat, role: "assistant",
                                 content: "Stored resident answer \(index)")
        }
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
            residentSuffix: PassiveVisualHistorySource.residentKeys(raw), residentWindowStart: 2, rowLimit: 2))
        let rows = adjacent.page.rows
        try #require(rows.map(\.messageID) == ["prefix-user", "prefix-answer"])
        // The two native marker namespaces are deliberately distinct, even
        // though the persisted prefix and resident rows share this one chat.
        let page = PassiveInlineHistoryPresentation.initial(.init(id: UUID(), scope: scope,
            nativeStamp: publication.stamp, rows: rows, logicalRowCount: 62, unreadPrefixCount: 0))
        let previewRegistry = PassiveLazyRowRegistry()
        previewRegistry.enter(stamp: page.previewStamp)
        let prefix = try rows.map { row in
            Message(id: row.messageID, role: row.role, content: try #require(row.visibleText),
                    isFinished: row.persistedIsFinished, timestamp: row.timestamp)
        }
        let markers = Dictionary(uniqueKeysWithValues: page.entries.map { ($0.row.messageID, $0) })
        let feed = ChatFeedRenderLogic.snapshot(from: prefix + raw)
        try #require(feed.messages.count == 62)
        let inline = OrdinaryInlineRows(feed: feed, markers: markers, stamp: page.previewStamp,
                                       registry: previewRegistry, hydration: nil)
        let content = InlineOwnedTextRoutingContent(inline: inline, publication: publication,
            runtime: runtime, ledger: ledger, services: services, lease: lease)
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
            publication: publication, previewRegistry: previewRegistry, lease: lease)
        #expect(bridge.messageCount(sessionId: chat) == 62)
        #expect(publication.rawIDs == raw.map(\.id))
    }

    private func verifyNativeLeaves(window: NSWindow, host: NSView,
        runtime: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger, page: PassiveInlineHistoryPresentation,
        publication: PassiveLazyPrependRuntime.Publication, previewRegistry: PassiveLazyRowRegistry,
        lease: PassiveTextPoolSceneLease) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        let entry = try #require(page.entries.first { $0.row.messageID == "prefix-answer" })
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let leaves = textViews(in: host)
            if let prefix = leaves.first(where: { $0.renderPoolRowReceipt?.messageID == "prefix-answer" }),
               let resident = leaves.first(where: { $0.renderPoolRowReceipt?.messageID == "resident-0" }),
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
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let actual = textViews(in: host).compactMap { $0.renderPoolRowReceipt?.messageID }
        Issue.record("Actual inline and canonical glyphs/marker receipts did not become visible; mounted=\(actual)")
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
