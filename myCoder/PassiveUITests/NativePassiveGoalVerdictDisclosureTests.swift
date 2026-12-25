import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// Exact reported status and unknown provenance checked independently of
/// the real mounted disclosure content. Captures its actual Button action
/// and native layout, not system AX or a test-only state toggle.
@MainActor
@Suite("Passive mounted goal verdict disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GOAL_VERDICT"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveGoalVerdictDisclosureTests {
    @Test("Two distinct reported messages disclose and retain only their own details")
    func independentCardDetails() async throws {
        try #require(TestRunDetector.isRunningTests)
        let first = try item(
            complete: true, gaps: [], reason: "A claims completion without independently recorded evidence.")
        let secondGaps = [
            String(repeating: "B's first missing requirement has no supporting record. ", count: 4),
            "B's second missing requirement is distinct."
        ]
        let second = try item(complete: false, gaps: secondGaps,
                              reason: "B reports gaps, not a verified independent result.")
        #expect(first.presentation.complete)
        #expect(first.presentation.notDone.isEmpty)
        #expect(first.presentation.reason == "A claims completion without independently recorded evidence.")
        #expect(!second.presentation.complete)
        #expect(second.presentation.notDone == secondGaps)
        #expect(second.presentation.reason == "B reports gaps, not a verified independent result.")
        #expect(first.presentation.title(language: .english) == "Reported complete")
        #expect(second.presentation.title(language: .english) == "Reported incomplete")
        #expect(first.presentation.sourceNotice(language: .english) == "Independent review not established")
        #expect(second.presentation.sourceNotice(language: .english) == "Independent review not established")

        let fixture = Fixture(items: [first, second])
        let receipt = Receipt()
        let mount = Mount(Probe(fixture: fixture, receipt: receipt))
        defer { mount.close() }
        try await wait(mount) {
            receipt.actions[first.id] != nil && receipt.actions[second.id] != nil
                && receipt.heights(mount.window, ids: [first.id, second.id]) != nil
        }
        let baseline = try #require(receipt.heights(mount.window, ids: [first.id, second.id]))
        let firstBase = try #require(baseline[first.id])
        let secondBase = try #require(baseline[second.id])
        try #require(firstBase > 10 && secondBase > 10)

        let secondButton = try #require(receipt.actions[second.id])
        secondButton.trigger()
        try await wait(mount) {
            guard let h = receipt.heights(mount.window, ids: [first.id, second.id]),
                  let f = h[first.id], let s = h[second.id] else { return false }
            return same(f, firstBase) && s > secondBase + 85
        }
        secondButton.trigger()
        try await wait(mount) {
            guard let h = receipt.heights(mount.window, ids: [first.id, second.id]),
                  let f = h[first.id], let s = h[second.id] else { return false }
            return same(f, firstBase) && same(s, secondBase)
        }

        let firstButton = try #require(receipt.actions[first.id])
        firstButton.trigger()
        try await wait(mount) {
            guard let h = receipt.heights(mount.window, ids: [first.id, second.id]),
                  let f = h[first.id], let s = h[second.id] else { return false }
            return f > firstBase + 25 && same(s, secondBase)
        }
        let firstExpanded = try #require(receipt.heights(mount.window, ids: [first.id, second.id])?[first.id])
        guard let oldOrder = receipt.order(first.id, second.id, in: mount.window) else {
            Issue.record("Missing initial native disclosure card order")
            return
        }
        fixture.items.reverse()
        try await wait(mount) {
            guard let h = receipt.heights(mount.window, ids: [first.id, second.id]),
                  let f = h[first.id], let s = h[second.id],
                  let order = receipt.order(first.id, second.id, in: mount.window) else { return false }
            return same(f, firstExpanded) && same(s, secondBase) && order != oldOrder
        }
        #expect(fixture.items == [second, first])
        let currentFirstButton = try #require(receipt.actions[first.id])
        currentFirstButton.trigger()
        try await wait(mount) {
            guard let h = receipt.heights(mount.window, ids: [first.id, second.id]),
                  let f = h[first.id], let s = h[second.id] else { return false }
            return same(f, firstBase) && same(s, secondBase)
        }
        #expect(fixture.items == [second, first])
    }

    fileprivate struct Item: Identifiable, Equatable {
        let id = UUID()
        let presentation: GoalVerdictPresentationLogic.Presentation
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        var items: [Item]
        init(items: [Item]) { self.items = items }
    }

    private func item(complete: Bool, gaps: [String], reason: String) throws -> Item {
        let json: [String: Any] = ["complete": complete, "notDone": gaps, "reason": reason]
        let data = try JSONSerialization.data(withJSONObject: json)
        let text = try #require(String(data: data, encoding: .utf8))
        let value = try #require(GoalVerdictPresentationLogic.presentation(in: text))
        return Item(presentation: value)
    }

    @MainActor
    private final class Receipt {
        var actions: [UUID: PrimitiveButtonStyleConfiguration] = [:]
        var markers: [UUID: NSView] = [:]

        func heights(_ window: NSWindow, ids: [UUID]) -> [UUID: CGFloat]? {
            var result: [UUID: CGFloat] = [:]
            for id in ids {
                guard let view = markers[id], view.window === window,
                      view.bounds.width > 200, view.bounds.height > 0 else { return nil }
                result[id] = view.bounds.height
            }
            return result
        }

        func order(_ first: UUID, _ second: UUID, in window: NSWindow) -> Bool? {
            guard let a = markers[first], let b = markers[second],
                  a.window === window, b.window === window else { return nil }
            let yA = a.convert(a.bounds, to: nil).midY
            let yB = b.convert(b.bounds, to: nil).midY
            guard abs(yA - yB) > 5 else { return nil }
            return yA > yB
        }
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let id: UUID
        let receipt: Receipt
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { receipt.actions[id] = configuration }
        }
    }

    private struct NativeMarker: NSViewRepresentable {
        let id: UUID
        let receipt: Receipt
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            receipt.markers[id] = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { receipt.markers[id] = view }
    }

    private struct Probe: View {
        let fixture: Fixture
        let receipt: Receipt
        private let palette = GoalVerdictCardPalette(textPrimary: .white, textSecondary: .gray,
                                                    textMuted: .gray, surface: .black, border: .white)

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(fixture.items) { item in
                    GoalVerdictCardContent(presentation: item.presentation, language: .english,
                                           palette: palette, style: CaptureStyle(id: item.id, receipt: receipt))
                        .frame(width: 320, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(NativeMarker(id: item.id, receipt: receipt))
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.interfaceFontScale, 1)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        init<V: View>(_ view: V) {
            _ = NSApplication.shared
            let frame = NSRect(x: -20_000, y: -20_000, width: 400, height: 620)
            let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
            self.window = window
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func same(_ actual: CGFloat, _ expected: CGFloat) -> Bool {
        abs(actual - expected) < 1
    }

    private func wait(_ mount: Mount, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.window.contentView?.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
