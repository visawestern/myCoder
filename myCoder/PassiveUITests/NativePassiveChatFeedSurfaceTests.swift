import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

fileprivate typealias SurfaceFeedOwner = ChatTurnDisplayPolicy.Owner
fileprivate typealias SurfaceFeedStamp = PassiveEagerRevealAnchorController.Stamp

fileprivate struct SurfaceFeedSeparatorFrame: Equatable, Sendable {
    let label: String
    let rect: CGRect
}

fileprivate struct SurfaceFeedSeparatorFrameKey: PreferenceKey {
    static let defaultValue: [SurfaceFeedSeparatorFrame] = []

    static func reduce(value: inout [SurfaceFeedSeparatorFrame], nextValue: () -> [SurfaceFeedSeparatorFrame]) {
        value.append(contentsOf: nextValue())
    }
}

@MainActor
fileprivate struct SurfaceFeedSeparatorLeaf: View {
    let label: String

    var body: some View {
        Color.clear.frame(width: 240, height: 8)
            .background(
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: SurfaceFeedSeparatorFrameKey.self,
                        value: [SurfaceFeedSeparatorFrame(
                            label: label, rect: geometry.frame(in: .named(ChatScrollSpace.content)))])
                }
            )
    }
}

@MainActor
fileprivate final class SurfaceFeedRecords {
    var frames: [String: CGRect] = [:]
    var packets: [PassiveEagerAnchorFramePacket] = []
    var separators: [SurfaceFeedSeparatorFrame] = []
    var receipts: [String: PassiveTextPoolRowReceipt] = [:]
    var updates: Set<String> = []
    var pairs: [String: Int] = [:]
}

@MainActor @Observable
fileprivate final class SurfaceFeedFixture {
    let capture = PassiveChatDisplayCapture(chatID: "surface-a", projectRoot: "/synthetic-surface")
    let owner: SurfaceFeedOwner
    let stamp: SurfaceFeedStamp
    let records = SurfaceFeedRecords()
    let feed: ChatFeedSnapshot
    var liveChatID: String? = "surface-a"

    init() {
        owner = .init(windowID: UUID(), chatID: "surface-a", displayGeneration: UUID())
        stamp = .init(owner: owner, revision: UUID(), layoutRevision: UUID(),
                      projectRoot: capture.projectRoot)
        let time = Date(timeIntervalSince1970: 42)
        let rows: [Message] = [
            .init(id: "u1", role: .user, content: "Question one", isFinished: true, timestamp: time),
            .init(id: "a1", role: .assistant, content: "Answer one", isFinished: true, timestamp: time.addingTimeInterval(1)),
            .init(id: "u2", role: .user, content: "Question two", isFinished: true, timestamp: time.addingTimeInterval(9)),
            .init(id: "a2", role: .assistant, content: "Answer two", isFinished: true, timestamp: time.addingTimeInterval(10))
        ]
        feed = ChatFeedRenderLogic.snapshot(from: rows)
    }
}

@MainActor
fileprivate struct SurfaceFeedMarker: NSViewRepresentable {
    let id: String
    let pair: Int?
    let receipt: PassiveTextPoolRowReceipt?
    let records: SurfaceFeedRecords

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        records.updates.insert(id)
        records.receipts[id] = receipt
        records.pairs[id] = pair
    }
}

@MainActor
fileprivate struct SurfaceFeedLeaf: View, Equatable {
    let id: String
    let pair: Int?
    let records: SurfaceFeedRecords
    @Environment(\.passiveTextPoolRowReceipt) private var receipt

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.pair == rhs.pair
    }

    var body: some View {
        SurfaceFeedMarker(id: id, pair: pair, receipt: receipt, records: records)
            .frame(width: 240, height: 24)
    }
}

@MainActor
fileprivate struct SurfaceFeedContent: View {
    let fixture: SurfaceFeedFixture

    var body: some View {
        // Read the live value in this body so a synthetic ownership rebind
        // invalidates the existing closure just like a real panel update.
        let liveChat = fixture.liveChatID
        ScrollView {
            PassiveChatFeedSurface.makeStack(
                usesEagerStack: true, viewportHeight: 360, capture: fixture.capture,
                boundOwner: .init(owner: fixture.owner, projectRoot: fixture.capture.projectRoot),
                loadingIndicator: { EmptyView() },
                rows: {
                    PassiveChatFeedSurface.makeRows(
                        feed: fixture.feed, frameStamp: fixture.stamp,
                        confirmedChatID: {
                            fixture.capture.confirmedChatID(chatID: liveChat,
                                                             projectRoot: fixture.capture.projectRoot)
                        },
                        separator: { SurfaceFeedSeparatorLeaf(label: $0) },
                        row: { message, pair in
                            SurfaceFeedLeaf(id: message.id, pair: pair, records: fixture.records)
                        })
                })
        }
        .chatScrollSpaceReporter()
        .environment(\.passiveTextPoolOwnerID, fixture.owner.windowID)
        .onPreferenceChange(ChatRowFrameKey.self) { fixture.records.frames = $0 }
        .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { fixture.records.packets = $0 }
        .onPreferenceChange(SurfaceFeedSeparatorFrameKey.self) { fixture.records.separators = $0 }
    }
}

fileprivate final class SurfaceFeedWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Exercises the same static stack and row composition called by the ordinary
/// ChatPanelView. Leaves are inert fixture rows; this is not full panel or
/// MessageRow payload-rendering acceptance. No profile, AppState or database.
@MainActor
@Suite("Native production passive feed surface", .serialized,
       .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveChatFeedSurfaceTests {
    @Test("Shared production builders preserve row frames, separator placement, live ownership and pair keys")
    func mountedRows() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = SurfaceFeedFixture()
        let expectedIDs = ["u1", "a1", "u2", "a2"]
        let actualIDs = fixture.feed.messages.map(\.id)
        try #require(actualIDs == expectedIDs)
        let expectedSeparator = "Worked for 8s"
        #expect(fixture.feed.separators == [nil, nil, expectedSeparator, nil])
        let frame = NSRect(x: -20_000, y: -20_000, width: 640, height: 360)
        let host = NSHostingView(rootView: SurfaceFeedContent(fixture: fixture))
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = SurfaceFeedWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        try await settle(window) {
            guard fixture.records.receipts.count == 4, fixture.records.packets.count == 4,
                  fixture.records.frames.count == 3, fixture.records.separators.count == 1,
                  let separator = fixture.records.separators.first else { return false }
            return separator.rect.minY.isFinite && separator.rect.maxY.isFinite
                && separator.rect.width > 0 && separator.rect.height > 0
        }
        let initialReceipts = fixture.records.receipts
        let packetIDs = fixture.records.packets.map(\.rowID)
        #expect(Set(packetIDs) == Set(expectedIDs))
        let orderedIDs = fixture.records.packets.sorted { $0.rect.minY < $1.rect.minY }.map(\.rowID)
        #expect(orderedIDs == expectedIDs)
        #expect(fixture.records.packets.allSatisfy { $0.stamp == fixture.stamp && $0.rect.height > 0 })
        #expect(Set(fixture.records.frames.keys) == Set(["u1", "u2", "a2"]))
        let separator = try #require(fixture.records.separators.first)
        #expect(fixture.records.separators.count == 1)
        #expect(separator.label == expectedSeparator)
        #expect(separator.rect.width > 0 && separator.rect.height > 0)
        let before = try #require(fixture.records.packets.first { $0.rowID == "a1" })
        let after = try #require(fixture.records.packets.first { $0.rowID == "u2" })
        #expect(separator.rect.minY >= before.rect.maxY)
        #expect(separator.rect.maxY <= after.rect.minY)
        for id in expectedIDs {
            #expect(initialReceipts[id]?.messageID == id)
            #expect(initialReceipts[id]?.display == fixture.owner)
            #expect(fixture.records.pairs[id] == fixture.feed.pairKeys[id])
        }

        fixture.liveChatID = "surface-b"
        try await settle(window) { fixture.records.receipts.isEmpty }
        #expect(Set(fixture.records.frames.keys) == Set(["u1", "u2", "a2"]))

        fixture.liveChatID = "surface-a"
        try await settle(window) { fixture.records.receipts.count == 4 }
        #expect(fixture.records.receipts == initialReceipts)
    }

    private func settle(_ window: NSWindow, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
        try #require(condition())
    }
}
