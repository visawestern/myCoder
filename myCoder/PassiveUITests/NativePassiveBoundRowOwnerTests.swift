import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class BoundRowOwnerFixtureState {
    var displayedChat = "synthetic-a"
    var rowChat = "synthetic-a"
    var visible = true
    var binding: PassiveChatDisplayScope.BoundOwner

    init(binding: PassiveChatDisplayScope.BoundOwner) {
        self.binding = binding
    }
}

/// Same stable visual input through the actual native representable.
@MainActor
private struct BoundRowOwnerEquatableLeaf: View, Equatable {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    let root: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.root == rhs.root }

    var body: some View {
        SelectableMarkdownTextView(
            text: "Fictional bound passive text.",
            fontSize: 14,
            textColor: Self.appearance.color(\.textPrimary),
            projectRoot: root,
            isLightInterface: true,
            appearance: Self.appearance
        )
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Actual native row, scene lease, bound structural generation and real detach.
/// No AppState, database, provider, user preferences or profile reads.
@MainActor
@Suite("Passive structural text owner binding", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveBoundRowOwnerTests {
    private typealias Owner = ChatTurnDisplayPolicy.Owner
    private typealias Binding = PassiveChatDisplayScope.BoundOwner

    @MainActor
    private struct Probe: View {
        let state: BoundRowOwnerFixtureState
        let root: String
        let usesLazyStack: Bool

        private var lazyStamp: PassiveLazyPrependStamp {
            let binding = state.binding
            let generation = binding.owner.displayGeneration
            return .init(owner: binding.owner, projectRoot: binding.projectRoot,
                         hydrationVisitID: generation, sourceRevision: generation, revision: generation)
        }

        @ViewBuilder
        private var feed: some View {
            if usesLazyStack {
                if state.visible {
                    let rowChat = state.rowChat
                    let snapshot = ChatFeedRenderLogic.snapshot(from: [
                        Message(id: "synthetic-row", role: .assistant, content: "Fictional bound passive text.",
                                isFinished: true, timestamp: Date(timeIntervalSince1970: 42))
                    ])
                    ScrollView {
                        PassiveChatFeedSurface.makeStack(
                            usesEagerStack: false, viewportHeight: 180,
                            capture: .init(chatID: state.displayedChat, projectRoot: root),
                            boundOwner: nil, lazyOwnerStamp: lazyStamp,
                            loadingIndicator: { EmptyView() },
                            rows: {
                                PassiveChatFeedSurface.makeRows(
                                    feed: snapshot, frameStamp: nil,
                                    confirmedChatID: { rowChat },
                                    separator: { _ in EmptyView() },
                                    row: { _, _ in BoundRowOwnerEquatableLeaf(root: root) })
                            })
                    }
                } else {
                    // Unmount the entire lazy feed; removing a child from a
                    // LazyVStack need not immediately dismantle its native view.
                    Color.clear
                }
            } else {
                Group {
                    if state.visible {
                        BoundRowOwnerEquatableLeaf(root: root)
                            .equatable()
                            .modifier(PassiveTextPoolRowScope(chatID: state.rowChat, messageID: "synthetic-row"))
                    } else {
                        Color.clear
                    }
                }
                .modifier(PassiveChatDisplayScope(chatID: state.displayedChat, projectRoot: root,
                                                  boundOwner: state.binding))
            }
        }

        var body: some View {
            feed
                .frame(width: 360, height: 180)
                .environment(\.interfaceFontScale, 1)
                .environment(\.codeDisplaySettings, CodeDisplaySettings())
                .environment(\.colorScheme, .light)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        let host: NSView
        // Retains the exact real scene lease for the mounted fixture lifetime.
        let lease: PassiveTextPoolSceneLease

        init<V: View>(_ root: V, index: Int, lease: PassiveTextPoolSceneLease) {
            self.lease = lease
            let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: 360, height: 180)
            let scoped = root.environment(\.passiveTextPoolOwnerID, lease.ownerID)
                .environment(\.passiveTextPoolReturnAuthorization, lease.returnAuthorization)
            host = NSHostingView(rootView: scoped)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            guard window.contentView != nil else { return }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    @Test("Two scenes and A-B-A use exact eager or lazy generation at native return",
          arguments: [false, true])
    func exactBoundReceipt(usesLazyStack: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = "/synthetic-bound-row-\(UUID().uuidString)"
        let pool = RenderedTextViewPool()
        let aLease = pool.createSceneLease(), bLease = pool.createSceneLease()
        let first = Owner(windowID: aLease.ownerID, chatID: "synthetic-a", displayGeneration: UUID())
        let other = Owner(windowID: bLease.ownerID, chatID: "synthetic-a", displayGeneration: UUID())
        let middle = Owner(windowID: aLease.ownerID, chatID: "synthetic-b", displayGeneration: UUID())
        let final = Owner(windowID: aLease.ownerID, chatID: "synthetic-a", displayGeneration: UUID())
        let aState = BoundRowOwnerFixtureState(binding: .init(owner: first, projectRoot: root))
        let bState = BoundRowOwnerFixtureState(binding: .init(owner: other, projectRoot: root))
        let a = Mount(Probe(state: aState, root: root, usesLazyStack: usesLazyStack), index: 0, lease: aLease)
        let b = Mount(Probe(state: bState, root: root, usesLazyStack: usesLazyStack), index: 1, lease: bLease)
        defer { a.close(); b.close() }

        let mounts = [a, b]
        try await wait(mounts, phase: "initial two-scene mount") {
            textView(in: a.host)?.renderPoolRowReceipt?.display == first
                && textView(in: b.host)?.renderPoolRowReceipt?.display == other
        }
        let aNative = try #require(textView(in: a.host))
        let bNative = try #require(textView(in: b.host))
        let bReceipt = try #require(bNative.renderPoolRowReceipt)
        #expect(aNative.renderPoolRowReceipt == .init(display: first, messageID: "synthetic-row"))
        #expect(bReceipt == .init(display: other, messageID: "synthetic-row"))

        // A stale binding and a delayed row must both fail closed, never get
        // a newly invented independent generation for the same scene.
        aState.displayedChat = "synthetic-b"
        try await wait(mounts, phase: "previous binding after displayed chat changes") { textView(in: a.host) === aNative && aNative.renderPoolRowReceipt == nil }
        aState.binding = .init(owner: middle, projectRoot: root)
        for _ in 0..<4 { try await layoutTick(mounts) }
        #expect(aNative.renderPoolRowReceipt == nil)
        aState.rowChat = "synthetic-b"
        try await wait(mounts, phase: "new binding and current row") { aNative.renderPoolRowReceipt?.display == middle }
        #expect(bNative.renderPoolRowReceipt == bReceipt)

        aState.displayedChat = "synthetic-a"
        aState.rowChat = "synthetic-a"
        aState.binding = .init(owner: final, projectRoot: root)
        try await wait(mounts, phase: "return A with new generation") { textView(in: a.host) === aNative && aNative.renderPoolRowReceipt?.display == final }
        let finalReceipt = try #require(aNative.renderPoolRowReceipt)
        #expect(finalReceipt == .init(display: final, messageID: "synthetic-row"))

        aState.binding = .init(owner: final, projectRoot: root + "/foreign")
        try await wait(mounts, phase: "foreign root rejected") { aNative.renderPoolRowReceipt == nil }
        aState.binding = .init(owner: final, projectRoot: root)
        try await wait(mounts, phase: "correct root restored") { aNative.renderPoolRowReceipt == finalReceipt }
        aState.binding = .init(owner: other, projectRoot: root)
        try await wait(mounts, phase: "foreign scene rejected") { aNative.renderPoolRowReceipt == nil }
        aState.binding = .init(owner: final, projectRoot: root)
        try await wait(mounts, phase: "correct scene restored") { aNative.renderPoolRowReceipt == finalReceipt }

        // Inject only the passive pool into the actual native leaves;
        // their already-mounted weak scene authorizations remain unchanged.
        // The scene host stays mounted while its feed is removed, so SwiftUI
        // must dismantle the native children and return them using the lease.
        aNative.renderPool = pool
        bNative.renderPool = pool
        aState.visible = false
        bState.visible = false
        try await wait(mounts, phase: "actual detach and scoped pool return") {
            pool.occupancy(receipt: finalReceipt) == 1
                && pool.occupancy(receipt: bReceipt) == 1
                && aNative.superview == nil && aNative.window == nil
                && bNative.superview == nil && bNative.window == nil
        }
        #expect(pool.occupancy(receipt: .init(display: first, messageID: "synthetic-row")) == 0)
        #expect(pool.occupancy(receipt: .init(display: middle, messageID: "synthetic-row")) == 0)
        let now = ContinuousClock.now
        #expect(pool.releaseDetached(display: first, authorizedMessageIDs: ["synthetic-row"],
                                     returnedAtOrBefore: now) == 0)
        #expect(pool.releaseDetached(display: final, authorizedMessageIDs: ["synthetic-row"],
                                     returnedAtOrBefore: now) == 1)
        #expect(pool.occupancy(receipt: bReceipt) == 1)
        #expect(pool.occupancy(receipt: finalReceipt) == 0)
        withExtendedLifetime((a.lease, b.lease)) {}
    }

    @Test("Lazy capture cannot accept byte-different chat or root identity")
    func byteExactCapture() {
        let root = "/fixture/caf\u{00e9}"
        let alternateRoot = "/fixture/cafe\u{0301}"
        let capture = PassiveChatDisplayCapture(chatID: "caf\u{00e9}", projectRoot: root)
        #expect(capture.confirmedChatID(chatID: "caf\u{00e9}", projectRoot: root) != nil)
        #expect(capture.confirmedChatID(chatID: "cafe\u{0301}", projectRoot: root) == nil)
        #expect(capture.confirmedChatID(chatID: "caf\u{00e9}", projectRoot: alternateRoot) == nil)
    }

    private func textView(in view: NSView) -> PathClickTextView? {
        if let text = view as? PathClickTextView { return text }
        for subview in view.subviews {
            if let text = textView(in: subview) { return text }
        }
        return nil
    }

    private func wait(_ mounts: [Mount], phase: String, until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed(), ContinuousClock.now < deadline {
            try await layoutTick(mounts)
        }
        if !observed() {
            let status = mounts.enumerated().map { index, mount in
                guard let leaf = textView(in: mount.host) else { return "scene \(index): no hosted leaf" }
                return "scene \(index): leaf=\(ObjectIdentifier(leaf)), receipt=\(String(describing: leaf.renderPoolRowReceipt))"
            }.joined(separator: "; ")
            print("Bound native row owner timed out [\(phase)]: \(status)")
        }
        try #require(observed(), "The exact native structural row owner did not arrive: \(phase)")
    }

    private func layoutTick(_ mounts: [Mount]) async throws {
        for mount in mounts {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(8))
    }
}
