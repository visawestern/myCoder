import AppKit
import Foundation
import SwiftUI
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Synthetic-only authority for the existing visual schedule. It never selects
/// an application chat, accesses a process bridge, or accepts a foreign reader.
enum NativePassiveRootTailMode: Equatable, Sendable {
    case settle, cancelAtOnePixel
}

@MainActor
final class NativePassiveRootTailScheduleProbe {
    let mode: NativePassiveRootTailMode
    private let owner: ChatTurnDisplayPolicy.Owner
    private let handle: PassiveChatScrollHandle
    private let tracking = ChatScrollTracking()
    private var mountID: UUID?
    private var receipt: PassiveChatScrollReceipt?
    private var startTask: Task<Void, Never>?
    private var scrollRequests = 0
    private var pins = 0
    private var completions = 0
    private(set) var finished = false
    private var cancelledAtOnePixel = false

    init(mode: NativePassiveRootTailMode, owner: ChatTurnDisplayPolicy.Owner, handle: PassiveChatScrollHandle) {
        self.mode = mode
        self.owner = owner
        self.handle = handle
    }

    var needsOnePixelCancellation: Bool {
        mode == .cancelAtOnePixel && pins == 1 && !cancelledAtOnePixel && !finished
    }

    func mount(proxy: ScrollViewProxy, mountID: UUID, latestID: @escaping () -> String?,
               sourceIsCurrent: @escaping () -> Bool) {
        retire()
        self.mountID = mountID
        // Wait for the actual isolated document probe, not any key window.
        startTask = Task { [weak self] in
            guard let self else { return }
            let deadline = ContinuousClock.now + .seconds(2)
            while !Task.isCancelled && self.mountID == mountID && sourceIsCurrent() && ContinuousClock.now < deadline {
                if self.handle.sceneID == self.owner.windowID,
                   let receipt = self.handle.attachmentReceipt(), self.handle.acceptsCurrent(receipt) {
                    self.receipt = receipt
                    self.start(proxy: proxy, mountID: mountID, receipt: receipt,
                               latestID: latestID, sourceIsCurrent: sourceIsCurrent)
                    return
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
        }
    }

    private func start(proxy: ScrollViewProxy, mountID: UUID, receipt: PassiveChatScrollReceipt,
                       latestID: @escaping () -> String?, sourceIsCurrent: @escaping () -> Bool) {
        let jump = tracking.beginTailJump()
        PassiveChatTailJumpSchedule.run(proxy: proxy, animated: false,
            latestMessageID: {
                self.scrollRequests += 1
                return latestID()
            },
            canSettle: {
                self.mountID == mountID && self.handle.acceptsCurrent(receipt) && sourceIsCurrent()
                    && self.tracking.pendingTailJump == jump && !self.tracking.isFollowSuppressed()
                    && !self.tracking.releasedByLiveOffset && self.handle.lastUserScrollAt == nil
                    && !self.handle.isUserScrolling()
            },
            finish: {
                self.tracking.finishTailJump(jump)
                if self.mountID == mountID { self.finished = true }
            },
            pin: {
                // This is exclusively the same existing scheduler's native
                // pin callback, directed to its exact local fixture reader.
                self.handle.pinToBottom()
                self.tracking.rememberLiveTail(self.handle.currentSnapshot(), backingScale: self.handle.scrollBackingScale)
                self.pins += 1
            },
            retryAdmission: { self.completions += 1 })
    }

    func cancelAtOnePixel(scroll: NSScrollView, window: NSWindow) throws {
        guard needsOnePixelCancellation else { return }
        let currentReceipt = try #require(receipt)
        let mapping = try #require(ChatScrollPrependMapping(scrollView: scroll))
        try #require(handle.acceptsCurrent(currentReceipt, expectedMapping: mapping))
        try #require(scroll.window === window && scroll.documentView?.isFlipped == true)
        let before = handle.currentSnapshot(), scale = handle.scrollBackingScale
        try #require(scale.isFinite && scale > 0)
        try #require(ChatScrollLogic.isAtPhysicalBottom(offsetY: before.offsetY, maxOffsetY: before.maxOffsetY, backingScale: scale))
        let pixel = 1 / scale
        // Negative control only: deliberately move this actual owned clip
        // ONE physical pixel away after the scheduler's first real pin.
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        clip.scroll(to: CGPoint(x: origin.x, y: origin.y - pixel))
        scroll.reflectScrolledClipView(clip)
        let after = handle.currentSnapshot()
        try #require(abs(after.maxOffsetY - before.maxOffsetY) < pixel / 10)
        try #require(abs(after.maxOffsetY - after.offsetY - pixel) < pixel / 10)
        var unexpectedPins = 0
        tracking.followLiveTailIfAllowed(after, wasFollowing: true, backingScale: scale) {
            unexpectedPins += 1
            return after
        }
        try #require(tracking.releasedByLiveOffset && unexpectedPins == 0)
        cancelledAtOnePixel = true
    }

    func verify(tailGap: CGFloat, pixel: CGFloat) throws {
        try #require(finished && tracking.pendingTailJump == nil)
        try #require(handle.acceptsCurrent(receipt))
        switch mode {
        case .settle:
            try #require(scrollRequests == 3 && pins == 2 && completions == 1)
            #expect(abs(tailGap) < pixel)
        case .cancelAtOnePixel:
            try #require(cancelledAtOnePixel && tracking.releasedByLiveOffset)
            try #require(scrollRequests == 2 && pins == 1 && completions == 0)
            #expect(abs(tailGap - pixel) < pixel / 10)
        }
        print("P01 visual_tail_schedule mode=\(mode) scrolls=\(scrollRequests) pins=\(pins) " +
              "completed=\(completions) actual_gap_pt=\(tailGap) pixel=\(pixel)")
    }

    func leave(mountID: UUID) {
        if self.mountID == mountID { retire() }
    }

    func retire() {
        startTask?.cancel()
        startTask = nil
        mountID = nil
        receipt = nil
        tracking.pendingTailJump = nil
    }
}

extension NativePassiveScrollRootOpeningTests {
    struct Opening {
        let started: ContinuousClock.Instant
        let raw: ChatFeedSnapshot
        let feed: ChatFeedSnapshot
        let eager: Bool
        let ticket: PassiveVisibleProseOpeningTiming.Ticket
        let stamp: PassiveEagerRevealAnchorController.Stamp?
    }

    @MainActor
    final class Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: MessageStore
        let root: URL
        let owner: ChatTurnDisplayPolicy.Owner
        let total: Int
        let candidate: Bool
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let timingScene: VisibleProseTimingFixture
        let ledger = PassiveChatRemountLedger()
        let anchor = PassiveEagerRevealAnchorController()
        let cache: WorkspaceRenderedRowsPresentation
        let handle: PassiveChatScrollHandle
        let tailProbe: NativePassiveRootTailScheduleProbe?
        let nativeOwner = NSObject()
        var button: PrimitiveButtonStyleConfiguration?
        var opening: Opening?

        init(total: Int, candidate: Bool, token: Int, tailMode: NativePassiveRootTailMode?) throws {
            self.total = total
            self.candidate = candidate
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-passive-root-\(UUID().uuidString)", isDirectory: true)
            try #require(!FileManager.default.fileExists(atPath: root.path))
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let chat = UUID().uuidString
            try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
            try db.insertSession(id: chat, projectId: "fixture", title: "Fixture", directory: root.path)
            try db.inTransaction {
                for index in 0..<total {
                    let user = index.isMultiple(of: 2)
                    let prose = "\(user ? "Question" : "Answer") \(String(format: "%06d", index)) sample \(String(format: "%06d", token))"
                    try db.insertMessage(id: "m\(index)", sessionId: chat, role: user ? "user" : "assistant",
                                         content: prose, isFinished: true)
                }
            }
            let sql = try #require(db.db)
            try sql.execute("UPDATE messages SET created_at = rowid")
            try sql.execute("PRAGMA query_only = ON")
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
            let cache = WorkspaceRenderedRowsPresentation(ownerID: owner.windowID)
            let color = Color.mimo.textPrimary
            let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected history writer") })
            let store = MessageStore(streamingWriter: writer, bridge: bridge, initialRenderAppearance: (color, true))
            store.renderedRows = cache.store
            store.markdownPrewarmProjectRoot = root.path
            store.markdownPrewarmFontSize = 14
            store.markdownPrewarmTextColor = color
            store.markdownPrewarmCodeSettings = CodeDisplaySettings()
            self.db = db; self.bridge = bridge; self.store = store; self.root = root
            self.owner = owner; self.cache = cache
            timingScene = .init(owner: owner, root: root.path)
            let handle = PassiveChatScrollHandle.scene(ownerID: owner.windowID)
            self.handle = handle
            self.tailProbe = tailMode.map { NativePassiveRootTailScheduleProbe(mode: $0, owner: owner, handle: handle) }
        }

        /// The fixture's button is the trigger; the timer starts before the
        /// same real local tail read, not after fixture preparation or layout.
        func open() throws -> Opening {
            let started = ContinuousClock.now
            try #require(timingScene.begin(timing, chatID: owner.chatID, now: started) != nil)
            store.currentSessionID = owner.chatID
            store.loadingSessionID = owner.chatID
            let openingID = UUID()
            store.openingHistoryID = openingID
            let scope = PassiveFreshOpeningIntent.Scope(owner: owner, projectRoot: root.path,
                hydrationVisitID: store.partsHydrationVisitID, openingID: openingID)
            let facts = PassiveFreshOpeningIntent.Conditions(isLocal: true, hasCachedOrMergedRows: false,
                hasPublishedNonemptyBody: false, hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
            var intent = PassiveFreshOpeningIntent()
            let began = intent.begin(scope: scope, previousVisitID: nil, conditions: facts)
            try #require(began)
            let read = store.loadFromDatabase(sessionId: owner.chatID, limit: ChatWindowLogic.initialTail,
                deferNavigator: true, passiveOpening: .init(sessionID: owner.chatID, openingID: openingID,
                                                            hydrationVisitID: scope.hydrationVisitID))
            // Same fixture completion boundary as the existing local source
            // benchmark, not the actual active ChatPanel selection lifecycle.
            store.loadedSessionID = owner.chatID
            store.cancelOpeningHistory()
            let canonical = ChatFeedRenderLogic.snapshot(from: store.messages)
            let eager = store.visibleUsesEagerFeedStack
            try #require(canonical.count == min(total, ChatWindowLogic.initialTail))
            try #require(!store.hasUnsavedHistoryChanges)
            let revision = UUID()
            var presented = canonical
            var stamp: PassiveEagerRevealAnchorController.Stamp?
            if candidate && total == 200 {
                let read = try #require(read)
                let completed = intent.complete(scope: scope, sourceRevision: revision)
                try #require(completed)
                let protected = try #require(store.passiveStructuralProtectedHistoryIDs(
                    sessionID: owner.chatID, visitID: scope.hydrationVisitID))
                let generation = try #require(db.startupReadReceipt)
                let candidateProof = intent.consume(scope: scope, sourceRevision: revision,
                    conditions: facts, eager: eager, databaseGeneration: generation,
                    read: read.read, raw: store.messages, canonical: canonical, protectedRawIDs: protected)
                let proof = try #require(candidateProof)
                let evidence = try #require(PassiveChatPresentationWindow.Evidence.validatedFreshOpening(
                    proof: proof, canonical: canonical, scope: scope, sourceRevision: revision, databaseGeneration: generation))
                let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
                presented = window.presentation(canonical: canonical, owner: owner)
                stamp = .init(owner: owner, revision: window.revision, layoutRevision: revision, projectRoot: root.path)
            }
            let ticket = try #require(timing.bind(owner: owner, projectRoot: root.path, panel: timingScene.panel))
            let result = Opening(started: started, raw: canonical, feed: presented, eager: eager, ticket: ticket, stamp: stamp)
            opening = result
            return result
        }

        func close() {
            tailProbe?.retire()
            if let opening { timing.cancel(intentID: opening.ticket.intentID) }
            store.scheduleMarkdownPrewarm(for: [])
            store.renderedPrewarmTask?.cancel()
            store.cancelOpeningHistory()
            store.currentSessionID = nil
        }
    }

    @Test("Existing actual visual tail schedule settles the owned offscreen ordinary root")
    func settledVisualTailScheduleOffscreen() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousTheme = Color.mimo.appThemeNow
        Color.mimo.setTheme(.paper)
        defer { Color.mimo.setTheme(previousTheme) }
        for total in [20, 200, 4_000] {
            let result = try await measure(total: total, candidate: true, token: total + 81_000,
                                           drawsToScreen: false, tailMode: .settle)
            #expect(result.draw == nil)
            #expect(abs(result.geometry.tailGap) < result.geometry.pixel)
        }
    }

    @Test("Actual one-pixel departure cancels the same scheduler's stale later visual steps")
    func staleVisualTailScheduleOnePixel() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousTheme = Color.mimo.appThemeNow
        Color.mimo.setTheme(.paper)
        defer { Color.mimo.setTheme(previousTheme) }
        let result = try await measure(total: 20, candidate: true, token: 82_000,
                                       drawsToScreen: false, tailMode: .cancelAtOnePixel)
        #expect(result.draw == nil)
        #expect(abs(result.geometry.tailGap - result.geometry.pixel) < result.geometry.pixel / 10)
    }
}
