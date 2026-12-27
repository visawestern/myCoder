import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// Passive native proof of a row-relative anchor for a structural reveal.
/// The fixture owns all rows and an exact local document. It does not call
/// the application's active store, navigator, scroll bridge, or any input API.
@MainActor
@Suite("Passive eager local reveal controller", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveEagerRevealControllerTests {
    private typealias Owner = ChatTurnDisplayPolicy.Owner
    static let viewportHeight: CGFloat = 240
    private static let markerPrefix = "passive-reveal-"

    struct Row: Identifiable {
        let id: String
        let height: CGFloat
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        let owner: ChatTurnDisplayPolicy.Owner
        let projectRoot = "synthetic-eager-reveal"
        let allRows: [Row]
        var rows: [Row]
        var stamp: PassiveEagerRevealAnchorController.Stamp
        var requestedID: String?
        var lastGrowth: CGFloat = 0
        @ObservationIgnored let ledger = PassiveChatRemountLedger()
        @ObservationIgnored let controller = PassiveEagerRevealAnchorController()
        @ObservationIgnored var packets: [PassiveEagerAnchorFramePacket] = []
        @ObservationIgnored var completed = false

        var remountScope: PassiveChatRemountLedger.Scope? {
            .init(sceneID: owner.windowID, chatID: owner.chatID, projectRoot: projectRoot)
        }

        init() {
            let localOwner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-eager-reveal", displayGeneration: UUID())
            let initial = (0..<13).flatMap { i in
                [Row(id: "u\(i)", height: 28),
                 Row(id: "a\(i)", height: i == 3 ? 380 : 36)]
            }
            owner = localOwner
            allRows = initial
            rows = Array(initial.dropFirst(6))
            stamp = .init(owner: localOwner, revision: UUID(), layoutRevision: UUID(),
                          projectRoot: "synthetic-eager-reveal")
        }

        func revealOlder(stamp next: PassiveEagerRevealAnchorController.Stamp) {
            rows = allRows
            lastGrowth = 80
            stamp = next
        }
    }

    struct Geometry: Equatable {
        let rowID: String
        let rowTopInViewport: CGFloat
        let rowTopInDocument: CGFloat
        let offsetY: CGFloat
        let maxOffsetY: CGFloat
        let backingScale: CGFloat
        let rowVisible: Bool
    }

    @Test("Production eager controller preserves assistant row and rejects incoherent frame receipts")
    func realControllerPreservesAnchor() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let originalIDs = fixture.rows.map { $0.id }
        #expect(fixture.rows.filter { $0.id.hasPrefix("u") }.count == 10)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        _ = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        fixture.requestedID = "a3"
        let initial = try await settled(mount, rowID: "a3") { $0.rowVisible && abs($0.rowTopInViewport) < 1 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.offsetY + ceil(40 / pixel) * pixel)
        let reading = try await settled(mount, rowID: "a3") {
            $0.rowVisible && $0.rowTopInViewport < -30 && $0.offsetY < $0.maxOffsetY
        }
        let anchor = try #require(fixture.controller.visibleAnchor(stamp: fixture.stamp, presentedIDs: originalIDs))
        #expect(anchor.rowID == "a3")
        #expect(anchor.visibleIDs == Set(["a3"]))
        #expect(!anchor.isAtPhysicalBottom)
        let good = fixture.packets
        #expect(good.count == originalIDs.count + 1)
        let extent = try #require(good.first { $0.kind == .contentExtent })
        let rowPackets = good.filter { $0.kind == .row }
        #expect(rowPackets.count == originalIDs.count)
        let wrongExtent = PassiveEagerAnchorFramePacket.contentExtent(
            stamp: fixture.stamp, size: CGSize(width: extent.rect.width + 17, height: extent.rect.height))
        #expect(!fixture.controller.publishFrames(rowPackets + [wrongExtent], stamp: fixture.stamp,
                                                  presentedIDs: originalIDs))
        #expect(!fixture.controller.publishFrames(rowPackets, stamp: fixture.stamp,
                                                  presentedIDs: originalIDs))
        #expect(!fixture.controller.publishFrames(rowPackets + [extent, extent], stamp: fixture.stamp,
                                                  presentedIDs: originalIDs))
        let packet = try #require(rowPackets.first)
        #expect(!fixture.controller.publishFrames(good + [packet], stamp: fixture.stamp,
                                                    presentedIDs: originalIDs))
        #expect(fixture.controller.visibleIDs(stamp: fixture.stamp, presentedIDs: originalIDs) == nil)
        #expect(!fixture.controller.publishFrames(Array(good.dropLast()), stamp: fixture.stamp,
                                                    presentedIDs: originalIDs))
        let foreignStamp = PassiveEagerRevealAnchorController.Stamp(
            owner: .init(windowID: fixture.owner.windowID, chatID: fixture.owner.chatID, displayGeneration: UUID()),
            revision: fixture.stamp.revision, layoutRevision: fixture.stamp.layoutRevision,
            projectRoot: fixture.projectRoot)
        // Restamp every packet coherently to the foreign generation. The
        // native document attachment's exact presentation owner still vetoes it.
        let foreignPackets = good.map { packet in
            packet.kind == .contentExtent
                ? PassiveEagerAnchorFramePacket.contentExtent(stamp: foreignStamp, size: packet.rect.size)
                : PassiveEagerAnchorFramePacket(stamp: foreignStamp, rowID: packet.rowID, rect: packet.rect)
        }
        #expect(!fixture.controller.publishFrames(foreignPackets, stamp: foreignStamp,
                                                  presentedIDs: originalIDs))
        #expect(fixture.controller.publishFrames(good, stamp: fixture.stamp, presentedIDs: originalIDs))
        let currentAnchor = try #require(fixture.controller.visibleAnchor(stamp: fixture.stamp, presentedIDs: originalIDs))
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(fixture.controller.arm(currentAnchor, newStamp: next,
                                       expectedPresentedIDs: fixture.allRows.map { $0.id }))
        fixture.revealOlder(stamp: next)

        // The fixture never calls a correction or proxy after publication.
        // Existing reporter callback and actual production controller must
        // perform the one allowed local anchor restore.
        let final = try await settled(mount, rowID: "a3") {
            $0.rowVisible && abs($0.rowTopInViewport - reading.rowTopInViewport) < pixel
                && $0.maxOffsetY > reading.maxOffsetY + 80
        }
        #expect(fixture.completed)
        #expect(abs(final.maxOffsetY - reading.maxOffsetY
                    - (final.rowTopInDocument - reading.rowTopInDocument) - 80) < 1)
        #expect(final.maxOffsetY - final.offsetY >= pixel)
        try move(scroll, from: final.offsetY, to: final.offsetY + pixel)
        let moved = try await settled(mount, rowID: "a3") { $0.offsetY > final.offsetY }
        #expect(!fixture.controller.completeIfPublished())
        let again = try #require(geometry(mount, rowID: "a3"))
        #expect(abs(again.offsetY - moved.offsetY) < 0.05)

        // Same scene/chat/root, but two actual re-bound display generations.
        // Old fully coherent packets must not acquire the new attachment.
        let firstOwnerStamp = fixture.stamp
        let firstPackets = fixture.packets
        fixture.stamp = .init(owner: foreignStamp.owner, revision: UUID(), layoutRevision: UUID(),
                              projectRoot: fixture.projectRoot)
        try await waitForFrameReceipt(fixture)
        let newOwner = ChatTurnDisplayPolicy.Owner(
            windowID: firstOwnerStamp.owner.windowID, chatID: firstOwnerStamp.owner.chatID,
            displayGeneration: UUID())
        fixture.stamp = .init(owner: newOwner, revision: UUID(), layoutRevision: UUID(),
                              projectRoot: fixture.projectRoot)
        try await waitForFrameReceipt(fixture)
        #expect(!fixture.controller.publishFrames(firstPackets, stamp: firstOwnerStamp,
                                                  presentedIDs: fixture.rows.map { $0.id }))
    }

    @Test("A native one-pixel reader movement before publication cancels pending reveal correction")
    func movementBeforePublicationCancels() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        _ = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        fixture.requestedID = "a3"
        let initial = try await settled(mount, rowID: "a3") { $0.rowVisible && abs($0.rowTopInViewport) < 1 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.offsetY + ceil(40 / pixel) * pixel)
        let reading = try await settled(mount, rowID: "a3") {
            $0.rowVisible && $0.rowTopInViewport < -30 && $0.offsetY < $0.maxOffsetY
        }
        let anchor = try #require(fixture.controller.visibleAnchor(
            stamp: fixture.stamp, presentedIDs: fixture.rows.map { $0.id }))
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(fixture.controller.arm(anchor, newStamp: next,
                                       expectedPresentedIDs: fixture.allRows.map { $0.id }))
        // Native bounds movement in the still-old layout, before any await or
        // publication. The marker's synchronous local movement guard cancels.
        try move(scroll, from: reading.offsetY, to: reading.offsetY + pixel)
        fixture.revealOlder(stamp: next)
        _ = try await settled(mount, rowID: "a3") { $0.maxOffsetY > reading.maxOffsetY + 80 }
        try await waitForFrameReceipt(fixture)
        #expect(!fixture.completed)
        #expect(!fixture.controller.completeIfPublished())
    }

    @Test("Explicit reveal from actual native bottom preserves old row and permits later target navigation")
    func bottomPrependThenExplicitTarget() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.maxOffsetY)
        _ = try await settled(mount, rowID: "a12") {
            $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel
        }
        try await waitForFrameReceipt(fixture)
        let anchor = try #require(fixture.controller.visibleAnchor(
            stamp: fixture.stamp, presentedIDs: fixture.rows.map { $0.id }))
        #expect(anchor.isAtPhysicalBottom)
        let reading = try #require(geometry(mount, rowID: anchor.rowID))
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(!fixture.controller.arm(anchor, newStamp: next,
                                        expectedPresentedIDs: fixture.allRows.map { $0.id }))
        #expect(fixture.controller.arm(anchor, newStamp: next,
                                       expectedPresentedIDs: fixture.allRows.map { $0.id }, allowBottom: true))
        fixture.revealOlder(stamp: next)
        let restored = try await settled(mount, rowID: anchor.rowID) {
            $0.rowVisible && abs($0.rowTopInViewport - reading.rowTopInViewport) < pixel
                && $0.maxOffsetY > reading.maxOffsetY + 80
        }
        #expect(fixture.completed)
        // The prepend preserved the actual old visible row, not the new
        // bottom after independent late growth. Explicit navigation follows
        // only a successful publication in the separate caller.
        #expect(restored.maxOffsetY - restored.offsetY >= pixel)
        #expect(abs(restored.maxOffsetY - restored.offsetY - 80) < pixel)
        try #require(fixture.completed)
        try #require(fixture.controller.visibleAnchor(
            stamp: fixture.stamp, presentedIDs: fixture.allRows.map { $0.id }) != nil)
        fixture.requestedID = "a0"
        let navigated = try await settled(mount, rowID: "a0") {
            $0.rowVisible && abs($0.rowTopInViewport) < pixel
        }
        #expect(navigated.maxOffsetY - navigated.offsetY >= pixel)
        #expect(!fixture.controller.completeIfPublished())
    }

    @Test("A native one-pixel move from actual bottom cancels explicit pending prepend")
    func bottomPrependUserMoveVeto() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.maxOffsetY)
        let bottom = try await settled(mount, rowID: "a12") {
            $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel
        }
        try await waitForFrameReceipt(fixture)
        let anchor = try #require(fixture.controller.visibleAnchor(
            stamp: fixture.stamp, presentedIDs: fixture.rows.map { $0.id }))
        #expect(anchor.isAtPhysicalBottom)
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(fixture.controller.arm(anchor, newStamp: next,
                                       expectedPresentedIDs: fixture.allRows.map { $0.id }, allowBottom: true))
        try move(scroll, from: bottom.offsetY, to: bottom.offsetY - pixel)
        fixture.revealOlder(stamp: next)
        _ = try await settled(mount, rowID: anchor.rowID) { $0.maxOffsetY > bottom.maxOffsetY + 80 }
        try await waitForFrameReceipt(fixture)
        #expect(!fixture.completed)
        #expect(!fixture.controller.completeIfPublished())
    }

    @Test("True native bottom permits exact full-to-ten-turn suffix trim and keeps all visible rows")
    func initialTrimAtNativeBottom() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        fixture.rows = fixture.allRows
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.maxOffsetY)
        let bottom = try await settled(mount, rowID: "a12") {
            $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel
        }
        try await waitForFrameReceipt(fixture)
        let originalIDs = fixture.rows.map { $0.id }
        let anchor = try #require(fixture.controller.visibleAnchor(stamp: fixture.stamp, presentedIDs: originalIDs))
        #expect(anchor.isAtPhysicalBottom)
        let oldAnchor = try #require(geometry(mount, rowID: anchor.rowID))
        let suffix = Array(fixture.allRows.dropFirst(6))
        let retainedIDs = suffix.map { $0.id }
        #expect(suffix.filter { $0.id.hasPrefix("u") }.count == 10)
        #expect(anchor.visibleIDs.isSubset(of: Set(retainedIDs)))
        #expect(markers(in: mount.host, id: "u0").count == 1)
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(!fixture.controller.arm(anchor, newStamp: next, expectedPresentedIDs: retainedIDs))
        #expect(fixture.controller.arm(anchor, newStamp: next,
                                       expectedPresentedIDs: retainedIDs, allowBottom: true))
        try #require(fixture.controller.mayPublishArmed(newStamp: next, expectedPresentedIDs: retainedIDs))
        fixture.rows = suffix
        fixture.stamp = next
        let final = try await settled(mount, rowID: anchor.rowID) {
            $0.rowVisible && $0.maxOffsetY < bottom.maxOffsetY
                && abs($0.maxOffsetY - $0.offsetY) < pixel
        }
        #expect(fixture.completed)
        #expect(abs(final.rowTopInViewport - oldAnchor.rowTopInViewport) < pixel)
        #expect(markers(in: mount.host, id: "u0").isEmpty)
        #expect(fixture.rows.map { $0.id } == retainedIDs)
        let newAnchor = try #require(fixture.controller.visibleAnchor(stamp: next, presentedIDs: retainedIDs))
        #expect(newAnchor.isAtPhysicalBottom)
        #expect(newAnchor.visibleIDs == anchor.visibleIDs)
        #expect(!fixture.controller.completeIfPublished())
    }

    @Test("One native pixel above bottom vetoes the trim publication itself")
    func initialTrimPublicationVetoAfterReaderMovement() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        fixture.rows = fixture.allRows
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await settled(mount, rowID: "a12") { $0.rowVisible && $0.maxOffsetY > 100 }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / initial.backingScale
        try move(scroll, from: initial.offsetY, to: initial.maxOffsetY)
        let bottom = try await settled(mount, rowID: "a12") {
            $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel
        }
        try await waitForFrameReceipt(fixture)
        let originalIDs = fixture.rows.map { $0.id }
        let anchor = try #require(fixture.controller.visibleAnchor(stamp: fixture.stamp, presentedIDs: originalIDs))
        #expect(anchor.isAtPhysicalBottom)
        let retainedIDs = fixture.allRows.dropFirst(6).map { $0.id }
        let next = PassiveEagerRevealAnchorController.Stamp(
            owner: fixture.owner, revision: UUID(), layoutRevision: UUID(), projectRoot: fixture.projectRoot)
        #expect(fixture.controller.arm(anchor, newStamp: next,
                                       expectedPresentedIDs: retainedIDs, allowBottom: true))
        #expect(fixture.controller.mayPublishArmed(newStamp: next, expectedPresentedIDs: retainedIDs))
        try move(scroll, from: bottom.offsetY, to: bottom.offsetY - pixel)
        // No await or layout between genuine native movement and veto.
        #expect(!fixture.controller.mayPublishArmed(newStamp: next, expectedPresentedIDs: retainedIDs))
        let reading = try await settled(mount, rowID: "a12") {
            abs($0.maxOffsetY - $0.offsetY - pixel) < 0.05
        }
        #expect(reading.maxOffsetY == bottom.maxOffsetY)
        #expect(fixture.rows.map { $0.id } == originalIDs)
        #expect(markers(in: mount.host, id: "u0").count == 1)
        let current = try #require(fixture.controller.visibleAnchor(stamp: fixture.stamp, presentedIDs: originalIDs))
        #expect(!current.isAtPhysicalBottom)
        #expect(!fixture.controller.arm(current, newStamp: next,
                                        expectedPresentedIDs: retainedIDs, allowBottom: true))
        #expect(!fixture.completed)
        #expect(!fixture.controller.completeIfPublished())
    }

    private func waitForFrameReceipt(_ fixture: Fixture) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if fixture.controller.visibleAnchor(stamp: fixture.stamp,
                                               presentedIDs: fixture.rows.map { $0.id }) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw Unsettled.geometry
    }

    func move(_ scroll: NSScrollView, from: CGFloat, to: CGFloat) throws {
        let doc = try #require(scroll.documentView)
        let clip = scroll.contentView
        try #require(doc.isFlipped == clip.isFlipped)
        let sign: CGFloat = doc.isFlipped ? 1 : -1
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * (to - from)))
        scroll.reflectScrolledClipView(clip)
    }

    private enum Unsettled: Error { case geometry }

    func settled(_ mount: Mount, rowID: String,
                         matches: (Geometry) -> Bool) async throws -> Geometry {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let current = geometry(mount, rowID: rowID), matches(current) {
                if previous == current { return current }
                previous = current
            } else { previous = nil }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw Unsettled.geometry
    }

    func scrolls(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrolls(in: $0) }
    }

    private func markers(in view: NSView, id: String) -> [NSView] {
        let own = view.identifier?.rawValue == Self.markerPrefix + id ? [view] : []
        return own + view.subviews.flatMap { markers(in: $0, id: id) }
    }

    private func geometry(_ mount: Mount, rowID: String) -> Geometry? {
        let found = markers(in: mount.host, id: rowID)
        let native = scrolls(in: mount.host)
        guard found.count == 1, native.count == 1,
              let row = found.first, let scroll = native.first,
              row.window === mount.window, scroll.window === mount.window,
              row.enclosingScrollView === scroll, let doc = scroll.documentView,
              row.isDescendant(of: doc), row.bounds.height > 0, row.bounds.width > 0,
              doc.bounds.height > 0, scroll.contentView.bounds.height > 0 else { return nil }
        let clip = scroll.contentView
        let viewRect = doc.convert(clip.bounds, from: clip)
        let inDocument = row.convert(row.bounds, to: doc)
        let inClip = row.convert(row.bounds, to: clip)
        let offset = doc.isFlipped ? viewRect.minY - doc.bounds.minY : doc.bounds.maxY - viewRect.maxY
        let rowDocY = doc.isFlipped ? inDocument.minY - doc.bounds.minY : doc.bounds.maxY - inDocument.maxY
        let viewportY = clip.isFlipped ? inClip.minY - clip.bounds.minY : clip.bounds.maxY - inClip.maxY
        let max = ChatScrollMath.maxOffset(contentHeight: doc.bounds.height, viewportHeight: clip.bounds.height)
        let scale = mount.window.backingScaleFactor
        guard offset.isFinite, max.isFinite, rowDocY.isFinite, viewportY.isFinite, scale > 0 else { return nil }
        let overlap = inClip.intersection(clip.bounds)
        let visible = !row.isHiddenOrHasHiddenAncestor && !overlap.isNull
            && overlap.height > 0 && overlap.width > 0
        return Geometry(rowID: rowID, rowTopInViewport: viewportY, rowTopInDocument: rowDocY,
                        offsetY: offset, maxOffsetY: max, backingScale: scale, rowVisible: visible)
    }

    private struct Content: View {
        let fixture: Fixture
        @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

        var body: some View {
            let stamp = fixture.stamp
            let ids = fixture.rows.map { $0.id }
            ScrollViewReader { proxy in
                ScrollView {
                    ChatFeedStackLayout.make(
                        usesEagerStack: true, viewportHeight: viewportHeight,
                        loadingIndicator: { EmptyView() },
                        rows: {
                            ForEach(fixture.rows) { row in
                                Marker(id: row.id).frame(width: 240, height: row.height
                                    + (row.id == "a12" ? fixture.lastGrowth : 0))
                                    .id(row.id)
                                    .chatRowFrameReporter(id: row.id, isUser: row.id.hasPrefix("u"),
                                                          passiveAnchorStamp: stamp)
                            }
                            Color.clear.frame(height: 1)
                        })
                        .background(PassiveChatRemountMarker(
                            ledger: fixture.ledger, scope: fixture.remountScope,
                            revealController: fixture.controller, revealOwner: stamp.owner)
                            .allowsHitTesting(false).accessibilityHidden(true))
                        .passiveEagerAnchorContentExtent(stamp: stamp)
                        .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                            fixture.packets = packets
                            // SwiftUI preferences precede the corresponding AppKit
                            // native layout. Only the latest exact publication is
                            // eligible on the following main queue turn.
                            DispatchQueue.main.async {
                                guard fixture.stamp == stamp, fixture.rows.map({ $0.id }) == ids,
                                      fixture.packets == packets else { return }
                                if fixture.controller.publishFrames(packets, stamp: stamp, presentedIDs: ids),
                                   fixture.controller.completeIfPublished() {
                                    fixture.completed = true
                                }
                            }
                        }
                }
                .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight, onUserScroll: { fixture.controller.cancel() }))
                .onChange(of: fixture.requestedID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }

    struct Marker: NSViewRepresentable {
        let id: String

        func makeNSView(context: Context) -> NSTextField {
            let view = NSTextField(labelWithString: id)
            view.identifier = NSUserInterfaceItemIdentifier(NativePassiveEagerRevealControllerTests.markerPrefix + id)
            return view
        }

        func updateNSView(_ view: NSTextField, context: Context) {
            view.stringValue = id
            view.identifier = NSUserInterfaceItemIdentifier(NativePassiveEagerRevealControllerTests.markerPrefix + id)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V, visibleOnScreen: Bool = false) {
            let frame: NSRect
            if visibleOnScreen, let screen = NSScreen.screens.first {
                let area = screen.visibleFrame
                frame = NSRect(x: area.midX - 160, y: area.midY - NativePassiveEagerRevealControllerTests.viewportHeight / 2,
                               width: 320, height: NativePassiveEagerRevealControllerTests.viewportHeight)
            } else {
                frame = NSRect(x: -20_000, y: -20_000, width: 320,
                               height: NativePassiveEagerRevealControllerTests.viewportHeight)
            }
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            // The normal fixture remains offscreen. Only the separate
            // explicitly opt-in positive-window test passes true.
            if visibleOnScreen { window.showPassiveTestWindow() }
            else { window.orderBack(nil) }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}

extension NSWindow {
    /// Only the opt-in positive fixtures call this. Show a non-key, noninteractive
    /// window in the current space, retaining every production occlusion check.
    func showPassiveTestWindow() {
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = .floating
        orderFrontRegardless()
        // SwiftPM has no NSApplication.run() to dequeue window-server
        // notifications. Only an actual occlusion event makes a test eligible.
        let app = NSApplication.shared
        let limit = Date().addingTimeInterval(0.5)
        while !occlusionState.contains(.visible), Date() < limit {
            if let event = app.nextEvent(matching: .any, until: limit, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
        }
    }
}
