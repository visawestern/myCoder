import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class RenderedRowsFixtureControl {
    var showsRow = false
}

@MainActor
fileprivate final class RenderedRowsFixtureReceipt {
    weak var owner: WorkspaceRenderedRowsPresentation?
    var sceneOwnerID: UUID?
    var leaseOwnerID: UUID?
}

fileprivate struct RenderedRowsFixtureSurface: View {
    @Environment(WorkspaceRenderedRowsPresentation.self) private var owner
    @Environment(\.passiveTextPoolOwnerID) private var sceneOwnerID
    @Environment(\.passiveTextPoolReturnAuthorization) private var returnAuthorization
    let source: MessageStore
    let fallback: RenderedMessageStore
    let control: RenderedRowsFixtureControl
    let receipt: RenderedRowsFixtureReceipt
    let rowMessage: Message
    let pairKey: Int
    let sessionID: String

    var body: some View {
        VStack {
            Text("Passive rendered-row fixture")
            if control.showsRow {
                MessageRow(message: rowMessage, projectRoot: "", sessionID: sessionID,
                           pairIndex: pairKey, theme: .dark)
            }
        }
        .onAppear {
            receipt.owner = owner
            receipt.sceneOwnerID = sceneOwnerID
            receipt.leaseOwnerID = returnAuthorization?.ownerID
            WorkspaceRenderedRowsPresentation.bindPrewarm(source, scene: owner, fallback: fallback)
        }
    }
}

fileprivate final class RenderedRowsFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Two independent passive mounts of the actual scene scope and MessageRow,
/// using genuine MessageStore prewarm/paging entry points and only fixture
/// content. No AppState, active chat, real database, profile, or provider.
@MainActor
@Suite("Passive mounted rendered row ownership", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceRenderedRowsScopeTests {
    @Test("Prewarm, page and mounted row share one scene cache; the same keys in another scene remain independent")
    func independentPrewarmPagingAndMountedRows() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let session = "same-fixture-chat"
        let warmed = Message(role: .user, content: "Fixture row seeded by prewarm")
        let visible = Message(role: .user, content: "Fixture row constructed by native rendering")
        let pairKey = ChatPairIndexLogic.stableKey(visible.id)
        let fallback = RenderedMessageStore()
        let textPool = RenderedTextViewPool()
        let sourceA = MessageStore(initialRenderAppearance: (.white, false))
        let sourceB = MessageStore(initialRenderAppearance: (.white, false))
        sourceA.currentSessionID = session
        sourceB.currentSessionID = session
        let controlA = RenderedRowsFixtureControl(), controlB = RenderedRowsFixtureControl()
        let receiptA = RenderedRowsFixtureReceipt(), receiptB = RenderedRowsFixtureReceipt()
        let first = mount(RenderedRowsFixtureSurface(source: sourceA, fallback: fallback,
                control: controlA, receipt: receiptA, rowMessage: visible, pairKey: pairKey, sessionID: session)
            .modifier(WorkspaceSidebarSceneScope(pool: textPool)), offset: 0)
        let second = mount(RenderedRowsFixtureSurface(source: sourceB, fallback: fallback,
                control: controlB, receipt: receiptB, rowMessage: visible, pairKey: pairKey, sessionID: session)
            .modifier(WorkspaceSidebarSceneScope(pool: textPool)), offset: 440)
        defer { close(first); close(second) }
        try await wait([first, second]) { receiptA.owner != nil && receiptB.owner != nil }
        let ownerA = try #require(receiptA.owner)
        let ownerB = try #require(receiptB.owner)
        let storeA = ownerA.store, storeB = ownerB.store
        #expect(ownerA.ownerID == receiptA.sceneOwnerID && ownerA.ownerID == receiptA.leaseOwnerID)
        #expect(ownerB.ownerID == receiptB.sceneOwnerID && ownerB.ownerID == receiptB.leaseOwnerID)
        #expect(ownerA.ownerID != ownerB.ownerID)
        #expect(storeA !== storeB && storeA !== fallback && storeB !== fallback)
        #expect(sourceA.renderedRows === storeA && sourceB.renderedRows === storeB)

        sourceA.scheduleRenderedPrewarm(messages: [warmed], projectRoot: nil)
        if let task = sourceA.renderedPrewarmTask { await task.value }
        #expect(storeA.occupancy(sessionID: session).rows == 1)
        #expect(storeB.occupancy(sessionID: session).rows == 0)

        // Older-page seeding uses the other panel's same scene store.
        let seeds = MessageStore.prepareRenderedSeeds(messages: [warmed], projectRoot: "")
        try #require(seeds.count == 1)
        sourceB.seedRenderedRows(Dictionary(uniqueKeysWithValues: seeds.map { ($0.messageID, $0.row) }),
                                 feedMessages: [warmed, visible], sessionId: session)
        #expect(storeA.occupancy(sessionID: session).rows == 1)
        #expect(storeB.occupancy(sessionID: session).rows == 1)

        // A new, non-prewarmed real MessageRow must populate only its own
        // store after mounting. This also fails if the row bypasses the
        // scene cache and reparses without storing.
        controlA.showsRow = true
        try await wait([first, second]) { storeA.occupancy(sessionID: session).rows == 2 }
        #expect(storeB.occupancy(sessionID: session).rows == 1)
        controlB.showsRow = true
        try await wait([first, second]) { storeB.occupancy(sessionID: session).rows == 2 }

        let key = RenderedMessageKey(sessionID: session, pairIndex: pairKey)
        let expected = RenderedPairBuilder.buildRow(message: visible, projectRoot: "").displayTexts
        #expect(storeA.record(for: key)?.rows[RenderedCacheID(visible.id)]?.displayTexts == expected)
        #expect(storeB.record(for: key)?.rows[RenderedCacheID(visible.id)]?.displayTexts == expected)
        #expect(fallback.occupancy(sessionID: session).rows == 0)

        close(first)
        // Only a deliberate fixture-local cache removal, not an enabled
        // eviction timer. Neither peer rows nor the shared fallback move.
        storeA.removeChat(sessionID: session)
        #expect(storeA.occupancy(sessionID: session).rows == 0)
        try await wait([second]) {
            storeB.occupancy(sessionID: session).rows == 2 && receiptB.owner === ownerB
        }
        #expect(storeB.record(for: key)?.rows[RenderedCacheID(visible.id)]?.displayTexts == expected)
        #expect(sourceB.renderedRows === storeB)
        #expect(fallback.occupancy(sessionID: session).rows == 0)
    }

    @Test("A direct mount without the scene scope still uses its existing fallback")
    func directFallback() {
        let fallback = RenderedMessageStore()
        let source = MessageStore(initialRenderAppearance: (.white, false))
        WorkspaceRenderedRowsPresentation.bindPrewarm(source, scene: nil, fallback: fallback)
        #expect(source.renderedRows === fallback)
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = RenderedRowsFixtureWindow(contentRect: frame, styleMask: [.borderless],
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
