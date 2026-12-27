import AppKit
import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// No screen activation, real AppKit text storage and actual owned host binding.
/// The protection gate is independent of the positive idle timer and its
/// native bottom receipt; the caller still has to prove those separately.
@MainActor
private final class IdleRemovedTextProtectionFixture {
    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let pool: RenderedTextViewPool
    let lease: PassiveTextPoolSceneLease
    let scope: PassiveLazyPrependRuntime.Scope
    let source: UUID
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 100))
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 280, height: 100),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    let raw: [String]
    var publication: PassiveLazyPrependRuntime.Publication
    private var hosts: [PassiveOwnedMarkdownTextHost] = []

    init() throws {
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let source = UUID(), raw = ["older", "extra", "retained"]
        let pool = RenderedTextViewPool(), lease = pool.createSceneLease()
        let scope = PassiveLazyPrependRuntime.Scope(
            owner: .init(windowID: lease.ownerID, chatID: "synthetic-protected", displayGeneration: UUID()),
            projectRoot: "/synthetic/protected", hydrationVisitID: UUID())
        self.runtime = runtime
        self.ledger = ledger
        self.pool = pool
        self.lease = lease
        self.scope = scope
        self.source = source
        self.raw = raw
        publication = try #require(runtime.stageBody(scope: scope, sourceRevision: source,
            rawIDs: raw, displayedIDs: ["older", "retained"], ledger: ledger))
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.contentView = scroll
        scroll.documentView = document
    }

    func bind(_ id: String) throws -> PathClickTextView {
        let host = PassiveOwnedMarkdownTextHost(frame: NSRect(x: 0, y: CGFloat(hosts.count * 60),
                                                               width: 240, height: 50))
        document.addSubview(host)
        hosts.append(host)
        let row = PassiveTextPoolRowReceipt(display: scope.owner, messageID: id)
        let leaf = try #require(host.bind(
            visit: runtime.registry.ownedText.offer(stamp: publication.stamp, rowID: id), receipt: row,
            make: {
                let text = PathClickTextView()
                text.string = "Synthetic native text " + id
                text.isEditable = false
                text.isSelectable = true
                text.renderPool = self.pool
                text.renderPoolOwnerID = self.scope.owner.windowID
                text.renderPoolReturnAuthorization = self.lease.returnAuthorization
                text.renderPoolRowReceipt = row
                text.beginPoolMount()
                return text
            }, update: { _ in }))
        try #require(leaf.window === window && leaf.isDescendant(of: document))
        return leaf
    }

    func changePublicationWithoutRebindingHosts() throws {
        publication = try #require(runtime.stageBody(scope: scope, sourceRevision: source, rawIDs: raw,
            displayedIDs: raw, ledger: ledger))
    }

    func permits(retained: [String] = ["retained"], in offered: NSScrollView? = nil) -> Bool {
        runtime.registry.ownedText.permitsIdleRemoval(old: publication, retainedIDs: retained, scroll: offered ?? scroll)
    }

    func close() {
        _ = window.makeFirstResponder(nil)
        for host in hosts { host.dismantleOwnedContent() }
        runtime.suspend()
        window.contentView = nil
        window.close()
    }
}

@MainActor
@Suite("Native active removed text protection", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveIdleRemovedTextProtectionTests {
    @Test("All removed fragments are checked again; retained and other scenes are independent")
    func selectionAfterReservation() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let local = try IdleRemovedTextProtectionFixture()
        defer { local.close() }
        let foreign = try IdleRemovedTextProtectionFixture()
        defer { foreign.close() }
        let first = try local.bind("older"), second = try local.bind("older")
        let retained = try local.bind("retained"), other = try foreign.bind("older")
        try #require(local.permits())
        // Initially a reservation may be made. Before publication, a second
        // native fragment acquires selection without a viewport movement.
        second.setSelectedRange(NSRange(location: 2, length: 4))
        try #require(second.selectedRange().length == 4 && first.selectedRange().length == 0)
        #expect(!local.permits())
        second.setSelectedRange(NSRange(location: 0, length: 0))
        retained.setSelectedRange(NSRange(location: 0, length: 3))
        other.setSelectedRange(NSRange(location: 0, length: 3))
        try #require(retained.selectedRange().length == 3 && other.selectedRange().length == 3)
        #expect(local.permits())
        #expect(!foreign.permits())
        #expect(!local.permits(in: foreign.scroll))
        #expect(!local.permits(retained: ["older"]))
        let originalOwner = second.renderPoolOwnerID
        second.renderPoolOwnerID = foreign.scope.owner.windowID
        #expect(!local.permits())
        second.renderPoolOwnerID = originalOwner
        #expect(local.permits())
        try local.changePublicationWithoutRebindingHosts()
        // A stale same-source registered fragment still owns native selection.
        first.setSelectedRange(NSRange(location: 1, length: 2))
        try #require(first.selectedRange().length == 2)
        #expect(!local.permits())
        first.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(local.permits())
        #expect(retained.selectedRange().length == 3 && other.selectedRange().length == 3)
    }

    @Test("Native first responder vetoes removal even with a collapsed selection")
    func collapsedSelectionWithFocus() throws {
        _ = NSApplication.shared
        let fixture = try IdleRemovedTextProtectionFixture()
        defer { fixture.close() }
        let older = try fixture.bind("older"), retained = try fixture.bind("retained")
        try #require(fixture.window.makeFirstResponder(older) && fixture.window.firstResponder === older)
        older.setSelectedRange(NSRange(location: 0, length: 0))
        try #require(!older.hasMarkedText() && older.selectedRange().length == 0)
        #expect(!fixture.permits())
        try #require(fixture.window.makeFirstResponder(retained) && fixture.window.firstResponder === retained)
        #expect(fixture.permits())
    }

    @Test("Native marked-text composition still vetoes with no selected characters or focus on that child")
    func markedComposition() throws {
        _ = NSApplication.shared
        let fixture = try IdleRemovedTextProtectionFixture()
        defer { fixture.close() }
        let older = try fixture.bind("older"), retained = try fixture.bind("retained")
        try #require(fixture.window.makeFirstResponder(retained))
        older.isEditable = true
        older.setSelectedRange(NSRange(location: 0, length: 0))
        older.setMarkedText("compose", selectedRange: NSRange(location: 7, length: 0),
                            replacementRange: NSRange(location: 0, length: 0))
        try #require(older.hasMarkedText() && older.selectedRange().length == 0
            && fixture.window.firstResponder !== older)
        #expect(!fixture.permits())
        older.unmarkText()
        older.setSelectedRange(NSRange(location: 0, length: 0))
        try #require(!older.hasMarkedText())
        #expect(fixture.permits())
    }

    @Test("A detached same-document fragment retains its real text selection")
    func detachedNativeSelection() throws {
        _ = NSApplication.shared
        let fixture = try IdleRemovedTextProtectionFixture()
        defer { fixture.close() }
        let older = try fixture.bind("older")
        let host = try #require(older.superview as? PassiveOwnedMarkdownTextHost)
        host.layoutSubtreeIfNeeded()
        host.removeFromSuperview()
        older.setSelectedRange(NSRange(location: 0, length: 4))
        try #require(older.window == nil && host.window == nil && older.selectedRange().length == 4)
        #expect(!fixture.permits())
        older.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(fixture.permits())
    }
}
