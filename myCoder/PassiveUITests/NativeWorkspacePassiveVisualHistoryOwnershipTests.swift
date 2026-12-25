import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderUI

@MainActor
fileprivate final class VisualHistorySceneReceipt {
    weak var holder: WorkspacePassiveVisualHistoryPresentation?
    var sceneID: UUID?
    var leaseOwnerID: UUID?
}

fileprivate struct VisualHistorySceneSurface: View {
    @Environment(WorkspacePassiveVisualHistoryPresentation.self) private var history
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @Environment(\.passiveTextPoolReturnAuthorization) private var authorization
    let receipt: VisualHistorySceneReceipt

    var body: some View {
        Text("Isolated passive visual-history scene")
            .onAppear {
                receipt.holder = history
                receipt.sceneID = sceneID
                receipt.leaseOwnerID = authorization?.ownerID
            }
    }
}

fileprivate final class VisualHistorySceneWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Actual mounted passive scene scopes and prepared visual history sources.
/// Both scenes intentionally share one fictional in-memory database. No
/// AppState, active project or chat selection, real user profile or provider.
@MainActor
@Suite("Mounted visual history scene ownership", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspacePassiveVisualHistoryOwnershipTests {
    @Test("Same-chat and byte-distinct-chat selections remain scene-local; closing one does not change the other")
    func independentSceneSelections() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let root = "/synthetic/visual-history-scene"
        let nfc = "chat-\u{00E9}"
        let nfd = nfc.decomposedStringWithCanonicalMapping
        try #require(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        try db.insertProject(id: root, name: "Fixture", path: root)
        for (chat, prefix) in [(nfc, "first"), (nfd, "second")] {
            try db.insertSession(id: chat, projectId: root, title: "Fixture", directory: root)
            try db.insertMessage(id: prefix + "-question", sessionId: chat, role: "user", content: "Fixture question")
            try db.insertMessage(id: prefix + "-answer", sessionId: chat, role: "assistant", content: "Fixture answer")
        }
        let textPool = RenderedTextViewPool()
        let receiptA = VisualHistorySceneReceipt(), receiptB = VisualHistorySceneReceipt()
        let first = mount(VisualHistorySceneSurface(receipt: receiptA)
            .modifier(WorkspaceSidebarSceneScope(pool: textPool, databaseBridge: bridge)), offset: 0)
        let second = mount(VisualHistorySceneSurface(receipt: receiptB)
            .modifier(WorkspaceSidebarSceneScope(pool: textPool, databaseBridge: bridge)), offset: 440)
        defer { close(first); close(second) }
        try await wait([first, second]) { receiptA.holder != nil && receiptB.holder != nil }
        let a = try #require(receiptA.holder)
        let b = try #require(receiptB.holder)
        #expect(a !== b && a.ownerID != b.ownerID)
        #expect(a.ownerID == receiptA.sceneID && a.ownerID == receiptA.leaseOwnerID)
        #expect(b.ownerID == receiptB.sceneID && b.ownerID == receiptB.leaseOwnerID)
        let sourceA = try #require(a.source(sceneID: a.ownerID, bridge: bridge))
        let sourceB = try #require(b.source(sceneID: b.ownerID, bridge: bridge))
        #expect(sourceA !== sourceB)
        #expect(sourceA.sceneID == a.ownerID && sourceB.sceneID == b.ownerID)
        #expect(a.source(sceneID: b.ownerID, bridge: bridge) == nil)
        let foreignBridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                           projectHomeDirectory: URL(fileURLWithPath: root))
        #expect(b.source(sceneID: b.ownerID, bridge: foreignBridge) == nil)

        let scopeA = scope(scene: a.ownerID, chat: nfc, root: root)
        let scopeB = scope(scene: b.ownerID, chat: nfc, root: root)
        let selectedA = try #require(a.select(scope: scopeA, sceneID: a.ownerID, bridge: bridge))
        let selectedB = try #require(b.select(scope: scopeB, sceneID: b.ownerID, bridge: bridge))
        #expect(a.select(scope: scopeA, sceneID: a.ownerID, bridge: bridge) == selectedA)
        #expect(b.select(scope: scopeA, sceneID: b.ownerID, bridge: bridge) == nil)
        #expect(b.select(scope: scopeB, sceneID: b.ownerID, bridge: foreignBridge) == nil)
        #expect(try sourceA.open(scope: scopeB) == nil)
        let readOpeningA = try sourceA.open(scope: selectedA.scope)
        let openingA = try #require(readOpeningA)
        let readOpeningB = try sourceB.open(scope: selectedB.scope)
        let openingB = try #require(readOpeningB)
        #expect(openingA.scope == selectedA.scope && openingA.interval.generation == selectedA.databaseGeneration)
        #expect(openingB.scope == selectedB.scope && openingB.interval.generation == selectedB.databaseGeneration)
        #expect(try pageIDs(sourceA, openingA, scopeA) == Set(["first-question", "first-answer"]))
        #expect(try pageIDs(sourceB, openingB, scopeB) == Set(["first-question", "first-answer"]))

        // Independent visual selection only: the alias is a different exact
        // stored chat. Keep the same visit and revision deliberately to prove
        // that byte-exact scope and the holder's own token reject an ABA.
        let differentScope = PassiveVisualHistoryScope(owner: .init(windowID: b.ownerID,
                chatID: nfd, displayGeneration: scopeB.owner.displayGeneration),
            projectRoot: root, sessionDirectory: root, hydrationVisitID: scopeB.hydrationVisitID,
            sourceRevision: scopeB.sourceRevision)
        let different = try #require(b.select(scope: differentScope, sceneID: b.ownerID, bridge: bridge))
        #expect(a.isCurrent(selectedA, sceneID: a.ownerID, bridge: bridge))
        #expect(!b.isCurrent(selectedB, sceneID: b.ownerID, bridge: bridge))
        let readDifferentOpening = try sourceB.open(scope: different.scope)
        let differentOpening = try #require(readDifferentOpening)
        #expect(try pageIDs(sourceB, differentOpening, differentScope) == Set(["second-question", "second-answer"]))
        #expect(try sourceB.readPage(opening: openingB, currentScope: differentScope, direction: .older) == nil)
        let back = try #require(b.select(scope: scopeB, sceneID: b.ownerID, bridge: bridge))
        #expect(back.scope == selectedB.scope && back.selectionID != selectedB.selectionID)
        #expect(!b.isCurrent(selectedB, sceneID: b.ownerID, bridge: bridge))
        let finalSelection = try #require(b.select(scope: differentScope, sceneID: b.ownerID, bridge: bridge))
        let readFinalOpening = try sourceB.open(scope: finalSelection.scope)
        let finalOpening = try #require(readFinalOpening)

        close(first)
        try await wait([second]) { receiptB.holder === b }
        b.clearSelection(sceneID: a.ownerID, bridge: bridge)
        b.clearSelection(sceneID: b.ownerID, bridge: foreignBridge)
        #expect(b.source(sceneID: b.ownerID, bridge: bridge) === sourceB)
        #expect(b.isCurrent(finalSelection, sceneID: b.ownerID, bridge: bridge))
        #expect(try pageIDs(sourceB, finalOpening, differentScope) == Set(["second-question", "second-answer"]))
        #expect(try db.countMessages(sessionId: nfc) == 2)
        #expect(try db.countMessages(sessionId: nfd) == 2)
    }

    @Test("A standalone passive holder without an explicit database cannot fall back to another source")
    func noDirectFallback() {
        let ownerID = UUID()
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: ownerID, bridge: nil)
        let bridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                   projectHomeDirectory: URL(fileURLWithPath: "/synthetic/no-visual-bridge"))
        let requested = scope(scene: ownerID, chat: "fixture", root: "/synthetic/no-visual-bridge")
        #expect(holder.source(sceneID: ownerID, bridge: bridge) == nil)
        #expect(holder.select(scope: requested, sceneID: ownerID, bridge: bridge) == nil)
        #expect(holder.selection == nil)
    }

    private func scope(scene: UUID, chat: String, root: String) -> PassiveVisualHistoryScope {
        .init(owner: .init(windowID: scene, chatID: chat, displayGeneration: UUID()),
              projectRoot: root, sessionDirectory: root, hydrationVisitID: UUID(), sourceRevision: UUID())
    }

    private func pageIDs(_ source: PassiveVisualHistorySource, _ opening: PassiveVisualHistorySource.Opening,
                         _ scope: PassiveVisualHistoryScope) throws -> Set<String> {
        let read = try source.readPage(opening: opening, currentScope: scope, direction: .older, rowLimit: 20)
        let page = try #require(read)
        return Set(page.rows.map(\.messageID))
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = VisualHistorySceneWindow(contentRect: frame, styleMask: [.borderless],
                                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
