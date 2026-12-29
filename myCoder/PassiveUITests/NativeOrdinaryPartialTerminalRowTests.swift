import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderTestSupport
@testable import MyCoderUI

/// Actual MessageRow + actual action-bar dimensions. No provider, real DB,
/// active chat, AX, pasteboard, click, or visible window.
@MainActor
@Suite("Ordinary interrupted assistant row admits its native action bar", .serialized,
       .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_ORDINARY_PARTIAL_ROW"] == "1"
                    && AppLog.scopedTestLogDestination != nil))
struct NativeOrdinaryPartialTerminalRowTests {
    private static let width: CGFloat = 440

    @MainActor
    private final class Receipt {
        var markers: [String: NSView] = [:]

        func heights(in window: NSWindow, keys: [String]) -> [String: CGFloat]? {
            var result: [String: CGFloat] = [:]
            for key in keys {
                guard let marker = markers[key], marker.window === window else { return nil }
                let rect = marker.convert(marker.bounds, to: nil)
                guard rect.height.isFinite, rect.height > 1,
                      rect.width.isFinite, abs(rect.width - NativeOrdinaryPartialTerminalRowTests.width) <= 1
                else { return nil }
                result[key] = rect.height
            }
            return result
        }
    }

    @MainActor
    private struct Marker: NSViewRepresentable {
        let key: String
        let receipt: Receipt

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            receipt.markers[key] = view
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            receipt.markers[key] = nsView
        }
    }

    private struct FixtureRow: Identifiable {
        let id: String
        let message: Message
    }

    @MainActor
    private struct MountedRows: View {
        let rows: [FixtureRow]
        let barSample: Message
        let receipt: Receipt

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { entry in
                    MessageRow(message: entry.message, projectRoot: "", theme: .dark)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: NativeOrdinaryPartialTerminalRowTests.width, alignment: .leading)
                        .background { Marker(key: entry.id, receipt: receipt) }
                }
                // Real action-bar builder as independent positive size control.
                MessageRow(message: barSample, projectRoot: "", theme: .dark)
                    .messageActions
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(width: NativeOrdinaryPartialTerminalRowTests.width, alignment: .leading)
                    .background { Marker(key: "bar", receipt: receipt) }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .dark)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @Test("Reasoning-only and notice-only failures gain native action height; streaming or noninterrupted twins do not",
          arguments: [false, true])
    func interruptedOnlyAdmitsActionBar(withReasoning: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = try #require(AppLog.scopedTestLogDestination)
        _ = NSApplication.shared
        let defaults = TestDefaults("ordinary-partial-terminal-row")
        defer { defaults.removeDomain() }

        let stamp = Date(timeIntervalSince1970: 42)
        var terminal = Message(id: UUID().uuidString, role: .assistant,
                               content: "", isStreaming: true, timestamp: stamp)
        MessageResponseMergeLogic.finalizeInterruptedTransportReply(
            &terminal, finalText: "", reasoning: withReasoning ? "Fictional reasoning" : "",
            timeline: [], usage: nil, rawEvents: [], failureNotice: "Synthetic interruption",
            reasoningStartedAt: nil, finishedAt: stamp)
        // Real terminal constructor; dimensions below are the row receipt.
        try #require(terminal.content.isEmpty && terminal.isFinished && terminal.wasInterrupted
                     && !terminal.isStreaming && terminal.rawResponses == nil)
        #expect(MessageDisplayLogic.shouldDisplay(terminal))

        func twin(streaming: Bool, interrupted: Bool) -> Message {
            .init(id: UUID().uuidString, role: .assistant, content: terminal.content,
                  isStreaming: streaming, parts: terminal.parts,
                  reasoning: terminal.reasoning, reasoningSegments: terminal.reasoningSegments,
                  isFinished: !streaming, wasInterrupted: interrupted,
                  reasoningStartedAt: terminal.reasoningStartedAt,
                  reasoningEndedAt: terminal.reasoningEndedAt, timestamp: stamp)
        }
        let rows: [FixtureRow] = [
            .init(id: "ordinary", message: twin(streaming: false, interrupted: false)),
            .init(id: "interrupted", message: terminal),
            .init(id: "streaming", message: twin(streaming: true, interrupted: false)),
            .init(id: "streaming-marker", message: twin(streaming: true, interrupted: true))
        ]
        let receipt = Receipt()
        let screens = NSScreen.screens.map(\.frame)
        try #require(!screens.isEmpty)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1_600,
                           y: (screens.map(\.minY).min() ?? 0) - 1_200,
                           width: 510, height: 760)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let keyBefore = NSApp.keyWindow
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.alphaValue = 0
        let host = NSHostingView(rootView: MountedRows(rows: rows, barSample: terminal, receipt: receipt)
            .defaultAppStorage(defaults))
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(!window.canBecomeKey && !window.canBecomeMain && !window.isKeyWindow
                     && !window.isMainWindow && window.alphaValue == 0
                     && NSApp.keyWindow === keyBefore
                     && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })

        let keys = rows.map(\.id) + ["bar"]
        let heights = try await settledHeights(window, receipt: receipt, keys: keys)
        let ordinary = try #require(heights["ordinary"])
        let interrupted = try #require(heights["interrupted"])
        let streaming = try #require(heights["streaming"])
        let streamingMarker = try #require(heights["streaming-marker"])
        let bar = try #require(heights["bar"])
        let gain = interrupted - ordinary
        // Difference must be the full actual bar plus ordinary stack gap.
        #expect(bar >= 24)
        #expect(gain >= bar - 1 && gain <= bar + 18)
        #expect(abs(streamingMarker - streaming) <= 1)
        #expect(!window.isKeyWindow && NSApp.keyWindow === keyBefore)
        print("OAG06_NATIVE_ROW reasoning=\(withReasoning) ordinary=\(ordinary) interrupted=\(interrupted) bar=\(bar) gain=\(gain) streaming=\(streaming) markedStreaming=\(streamingMarker)")
    }

    private func settledHeights(_ window: NSWindow, receipt: Receipt,
                                keys: [String]) async throws -> [String: CGFloat] {
        let deadline = ContinuousClock.now + .seconds(6)
        var previous: [String: CGFloat]?
        var stableSamples = 0
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try #require(!window.isKeyWindow && window.alphaValue == 0)
            if let current = receipt.heights(in: window, keys: keys) {
                if let previous, keys.allSatisfy({ key in
                    guard let a = previous[key], let b = current[key] else { return false }
                    return abs(a - b) <= 0.25
                }) {
                    stableSamples += 1
                } else { stableSamples = 0 }
                previous = current
                if stableSamples >= 4 { return current }
            } else {
                previous = nil
                stableSamples = 0
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The real native MessageRow frames did not settle offscreen")
        throw CancellationError()
    }
}
