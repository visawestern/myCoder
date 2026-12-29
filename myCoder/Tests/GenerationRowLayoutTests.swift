import AppKit
import SwiftUI
import Observation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderServicesLogging
@testable import MyCoderUI

@MainActor
struct GenerationRowLayoutTests {
    @Test func retryAtNarrowAndWideWidths() {
        let store = GenerationLogStore()
        let signal = RetryNowSignal()
        signal.setWaiting(true)
        store.setStatus(sessionID: "retry", "HTTP 429 " + String(repeating: "limit", count: 100))
        for width: CGFloat in [300, 600, 1200] {
            let view = GenerationRowLayout {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Retry 7").lineLimit(1)
                    GenerationStatusText(sessionID: "retry", retrySignal: signal, store: store,
                                         appearance: .init(theme: .dark, language: .english)) { ticket in
                        _ = signal.request(inWait: ticket)
                    }
                }
            }
            let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 300))
            #expect(size.width <= width * 0.7 + 1)
            #expect(size.height >= 28)
        }
        let ticket = signal.requestableWaitID
        #expect(ticket != nil)
        if let ticket {
            signal.request(inWait: ticket)
            #expect(signal.consume())
            signal.request(inWait: ticket)
            #expect(!signal.consume())
        }
        signal.setWaiting(false)
    }
}

/// Geometry and the actual production status/button receipt, mounted away
/// from every screen. No AX interrogation, global input, model or user DB.
@MainActor
@Suite("Offscreen native retry status", .serialized, .timeLimit(.minutes(1)))
struct NativeGenerationRetryLayoutTests {
    fileprivate struct Scope {
        let sessionID: String?
        let visitID: UUID
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        var scope = Scope(sessionID: "a", visitID: UUID())
        let center = TurnPhaseCenter()
        let logs = GenerationLogStore()
        @ObservationIgnored var frames: [GenerationStatusFixtureKey: CGRect] = [:]
        @ObservationIgnored var controls: [UUID: PrimitiveButtonStyleConfiguration] = [:]
        @ObservationIgnored var events: [String] = []

        var hooks: GenerationStatusMountedFixture {
            GenerationStatusMountedFixture(visitID: scope.visitID,
                control: { [weak self] visitID, configuration in
                    self?.controls[visitID] = configuration
                    self?.events.append("control \(visitID.uuidString.prefix(8)) \(configuration != nil)")
                })
        }

        /// - Input: Complete preference value from the actual mounted view hierarchy.
        /// - Output: Replace the old geometry snapshot, never patch it by stale callbacks.
        /// - What: A current child remains measured when earlier visit views disappear.
        /// - Dependencies: GenerationStatusFixtureFrames.
        func recordFrames(_ value: [GenerationStatusFixtureKey: CGRect]) {
            frames = value
            let keys = value.keys.map { key in
                "\(key.visitID.uuidString.prefix(8)):\(key.region == .retry ? "retry" : "status")"
            }.sorted().joined(separator: ",")
            events.append("frames [\(keys)]")
        }

        /// - Input: The synthetic feed's next visible chat.
        /// - Output: A new visit nonce, even when revisiting the same chat.
        /// - What: Mirrors the production A/B/A feed visit boundary.
        /// - Dependencies: Scope, UUID.
        func visit(_ sessionID: String?) {
            scope = Scope(sessionID: sessionID, visitID: UUID())
        }
    }

    private struct Sample: View {
        let fixture: Fixture
        let width: CGFloat

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                GenerationRowLayout {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkle").interfaceFont(size: 12)
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                        Text("Retry 999").interfaceFont(size: 12).lineLimit(1)
                        GenerationStatusText(sessionID: fixture.scope.sessionID,
                                             visitID: fixture.scope.visitID,
                                             retryCenter: fixture.center, store: fixture.logs,
                                             appearance: .init(theme: .dark, language: .english),
                                             fixture: fixture.hooks) {
                            (fixture.scope.sessionID, fixture.scope.visitID)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(width: width, height: 300)
            .coordinateSpace(name: GenerationStatusMountedFixture.coordinateSpace)
            .onPreferenceChange(GenerationStatusFixtureFrames.self) { value in
                fixture.recordFrames(value)
            }
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: FixtureWindow

        init(root: Sample) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens.map(\.frame)
            let minX = screens.map(\.minX).min() ?? 0
            let frame = NSRect(x: minX - root.width - 20_000, y: -20_000,
                               width: root.width, height: 300)
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            try #require(screens.allSatisfy { !$0.intersects(window.frame) })
            window.orderBack(nil)
            guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
                  screens.allSatisfy({ !$0.intersects(window.frame) }) else {
                window.orderOut(nil)
                throw CancellationError()
            }
        }

        /// - Input: None.
        /// - Output: The isolated native mount is retired.
        /// - What: Do not keep any window, view or observer alive.
        /// - Dependencies: NSWindow.
        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    @Test("The status text and actual retry arrow both fit within 70% of every chat width",
          arguments: [CGFloat(300), 600, 1200])
    func realChildFrames(width: CGFloat) async throws {
        let fixture = Fixture()
        let turn = fixture.center.begin(sessionID: "a", assistantID: "message")
        let signal = try #require(fixture.center.retrySignal(for: turn))
        signal.setWaiting(true)
        defer { signal.setWaiting(false) }
        let long = "HTTP 429 " + String(repeating: "long synthetic limit ", count: 100)
        fixture.logs.setStatus(sessionID: "a", long)
        let mount = try Mount(root: Sample(fixture: fixture, width: width))
        defer { mount.close(); fixture.controls.removeAll() }
        let visit = fixture.scope.visitID
        let textKey = GenerationStatusFixtureKey(visitID: visit, region: .status(long))
        let retryKey = GenerationStatusFixtureKey(visitID: visit, region: .retry)
        let pair = try await wait("Mounted status and retry arrow must both expose finite nonempty frames", mount: mount) {
            guard let text = fixture.frames[textKey], let button = fixture.frames[retryKey],
                  self.valid(text), self.valid(button), mount.host.window === mount.window else {
                return nil as (CGRect, CGRect)?
            }
            return (text, button)
        }
        let cap = width * 0.7
        #expect(pair.0.minX >= -1)
        #expect(pair.1.minX >= -1)
        #expect(pair.0.maxX <= cap + 1, "Actual status text, not the outer Layout size")
        #expect(pair.1.maxX <= cap + 1, "Actual retry button, not the outer Layout size")
        #expect(pair.0.maxX <= pair.1.minX + 1, "Retry button must not overlap its status text")
        #expect(pair.1.width >= 27 && pair.1.height >= 27)

        // A long 429 must actually wrap, not merely have a bounded enclosing layout.
        fixture.logs.setStatus(sessionID: "a", "!")
        let shortKey = GenerationStatusFixtureKey(visitID: visit, region: .status("!"))
        let short = try await wait("One short status establishes the native single-line height", mount: mount) {
            guard let frame = fixture.frames[shortKey], self.valid(frame) else { return nil as CGRect? }
            return frame
        }
        #expect(pair.0.height > short.height + 4, "Long status must occupy more than one native text line")
        #expect(mount.window.alphaValue == 0 && !mount.window.isKeyWindow && !mount.window.isMainWindow)
    }

    @Test("Mounted retry action follows A to B to A without interrupting the sibling chat")
    func realButtonFollowsVisibleOwner() async throws {
        let fixture = Fixture()
        let turnA = fixture.center.begin(sessionID: "a", assistantID: "same-row")
        let turnB = fixture.center.begin(sessionID: "b", assistantID: "same-row")
        let signalA = try #require(fixture.center.retrySignal(for: turnA))
        let signalB = try #require(fixture.center.retrySignal(for: turnB))
        signalA.setWaiting(true)
        signalB.setWaiting(true)
        defer {
            signalA.setWaiting(false)
            signalB.setWaiting(false)
        }
        let textA = "HTTP 429 synthetic A"
        let textB = "HTTP 429 synthetic B"
        fixture.logs.setStatus(sessionID: "a", textA)
        fixture.logs.setStatus(sessionID: "b", textB)
        let mount = try Mount(root: Sample(fixture: fixture, width: 600))
        defer { mount.close(); fixture.controls.removeAll() }

        let firstA = try await currentRetry(fixture, text: textA, step: "first A", mount: mount)
        fixture.visit("b")
        let b = try await currentRetry(fixture, text: textB, step: "switch B", mount: mount)
        firstA.trigger()
        #expect(!signalA.consume() && !signalB.consume(), "A retired mounted button cannot dispatch in B")
        b.trigger()
        try await waitForRetryRetirement(fixture, text: textB, step: "retire B", mount: mount)
        #expect(signalB.consume())
        #expect(!signalB.consume())
        #expect(!signalA.consume())

        fixture.visit("a")
        let a = try await currentRetry(fixture, text: textA, step: "return A", mount: mount)
        firstA.trigger()
        #expect(!signalA.consume(), "Returning to the same chat does not reauthorize its old button")
        a.trigger()
        try await waitForRetryRetirement(fixture, text: textA, step: "retire A", mount: mount)
        #expect(signalA.consume())
        #expect(!signalA.consume() && !signalB.consume())
        #expect(mount.window.alphaValue == 0 && !mount.window.isKeyWindow && !mount.window.isMainWindow)
    }

    private func currentRetry(_ fixture: Fixture, text: String, step: String, mount: Mount) async throws
        -> PrimitiveButtonStyleConfiguration {
        let visit = fixture.scope.visitID
        let status = GenerationStatusFixtureKey(visitID: visit, region: .status(text))
        let retry = GenerationStatusFixtureKey(visitID: visit, region: .retry)
        return try await wait("\(step): current chat must mount its own status and real retry button receipt",
                              mount: mount, details: { diagnostic(fixture, status: status, retry: retry) }) {
            guard let text = fixture.frames[status], let button = fixture.frames[retry],
                  self.valid(text), self.valid(button) else { return nil as PrimitiveButtonStyleConfiguration? }
            return fixture.controls[visit]
        }
    }

    private func waitForRetryRetirement(_ fixture: Fixture, text: String, step: String, mount: Mount) async throws {
        let visit = fixture.scope.visitID
        let status = GenerationStatusFixtureKey(visitID: visit, region: .status(text))
        let retry = GenerationStatusFixtureKey(visitID: visit, region: .retry)
        _ = try await wait("\(step): accepted retry retires only its own button while status remains mounted",
                           mount: mount, details: { diagnostic(fixture, status: status, retry: retry) }) {
            guard let text = fixture.frames[status], self.valid(text),
                  fixture.controls[visit] == nil, fixture.frames[retry] == nil else { return nil as Bool? }
            return true
        }
    }

    private func diagnostic(_ fixture: Fixture, status: GenerationStatusFixtureKey,
                            retry: GenerationStatusFixtureKey) -> String {
        let visit = fixture.scope.visitID
        let live = fixture.center.retryPresentation(for: fixture.scope.sessionID, visitID: visit)
        let statusFrame = fixture.frames[status].map { valid($0) } ?? false
        let retryFrame = fixture.frames[retry].map { valid($0) } ?? false
        let receipt = fixture.controls[visit] != nil
        let recent = fixture.events.suffix(16).joined(separator: "; ")
        return "visit=\(visit.uuidString.prefix(8)) scope=\(fixture.scope.sessionID ?? "nil") status=\(statusFrame) retry=\(retryFrame) receipt=\(receipt) live=\(live != nil) wait=\(live?.signal.requestableWaitID != nil) frames=\(fixture.frames.count) controls=\(fixture.controls.count) events=[\(recent)]"
    }

    private func valid(_ frame: CGRect) -> Bool {
        frame.width > 1 && frame.height > 1 && frame.minX.isFinite && frame.minY.isFinite
            && frame.maxX.isFinite && frame.maxY.isFinite
    }

    private func wait<T>(_ explanation: String, mount: Mount,
                         details: () -> String = { "" }, sample: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let value = sample() { return value }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return try #require(sample(), Comment(rawValue: explanation + " " + details()))
    }
}
