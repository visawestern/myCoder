import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Independent mounted geometry coverage with explicit synthetic appearance
/// and display settings. This is not an accessibility or button-action test:
/// the experimental AX positive control could not be evaluated on the native
/// host (accessibility API unavailable). Existing full QA/AX suites remain
/// unchanged. Opt in because a real window server is needed for layout.
@MainActor
@Suite("Standalone passive leaf geometry", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_STANDALONE_PASSIVE_UI"] == "1"))
struct StandalonePassiveLeafTests {
    private static let controlID = "standalone-passive-leaf.positive-control"
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    private static let code = "// " + String(repeating: "syntheticWideWord ", count: 14)
        + "\nlet second = 2\nlet third = 3"

    @MainActor @Observable
    fileprivate final class SampleState {
        var numbers = false
        var renderedHeight: CGFloat = 0
        var controlMounted = false
        var controlPressed = false
    }

    @Test("In-memory numbering settings change real mounted wrapping and scrolling")
    func numberingUsesExplicitSettings() async throws {
        let sample = SampleState()
        let mount = Mount(NumberingSample(sample: sample))
        defer { mount.close() }
        // This scenario checks mounted geometry, not the separate AX gutter.
        let baselineHeight = try await wait(in: mount, "Unnumbered code must be mounted and laid out") {
            guard mount.host.window === mount.window, mount.host.bounds.width > 50,
                  sample.renderedHeight > 60 else { return nil as CGFloat? }
            return sample.renderedHeight
        }
        #expect(wideScrolls(in: mount.host).isEmpty)
        sample.numbers = true
        let scroll = try await wait(in: mount, "Numbered code must mount a wide scroll viewport") {
            let scrolls = wideScrolls(in: mount.host)
            guard sample.renderedHeight + 15 < baselineHeight, scrolls.count == 1 else {
                return nil as NSScrollView?
            }
            return scrolls.first
        }
        let clip = scroll.contentView
        let oldX = clip.bounds.minX
        clip.scroll(to: NSPoint(x: oldX + 60, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        #expect(clip.bounds.minX > oldX + 30)
        sample.numbers = false
        _ = try await wait(in: mount, "Original wrapped layout must return") {
            wideScrolls(in: mount.host).isEmpty && abs(sample.renderedHeight - baselineHeight) < 2 ? true : nil
        }
    }

    private struct NumberingSample: View {
        @Bindable var sample: SampleState

        var body: some View {
            VStack {
                Control(sample: sample)
                CodeBlockSpoilerView(language: "swift", code: code, startsExpanded: true, appearance: appearance)
                    .environment(\.codeDisplaySettings,
                                  CodeDisplaySettings(showLineNumbers: sample.numbers, wrapLongLines: true))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sample.renderedHeight = $0 }
                Spacer(minLength: 0)
            }
            .padding(12)
        }
    }

    // Preserve the rendered sibling from the passing mounted geometry probe.
    // It supplies no receipt or substitute assertion for unavailable AX.
    private struct Control: View {
        let sample: SampleState

        var body: some View {
            Button("Standalone QA control") { sample.controlPressed = true }
                .accessibilityIdentifier(controlID)
                .onAppear { sample.controlMounted = true }
        }
    }

    private func wideScrolls(in root: NSView) -> [NSScrollView] {
        let here = (root as? NSScrollView).flatMap { scroll -> NSScrollView? in
            guard let document = scroll.documentView, scroll.contentView.bounds.width > 50,
                  document.frame.width > scroll.contentView.bounds.width + 30 else { return nil }
            return scroll
        }.map { [$0] } ?? []
        return here + root.subviews.flatMap { wideScrolls(in: $0) }
    }

    private func wait<T>(in mount: Mount, _ failure: String, details: (() -> String)? = nil,
                         _ sample: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let value = sample() { return value }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let last = sample()
        let message = details.map { "\(failure) [\($0())]" } ?? failure
        return try #require(last, Comment(rawValue: message))
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            _ = NSApplication.shared
            let frame = NSRect(x: -20_000, y: -20_000, width: 400, height: 540)
            host = NSHostingView(rootView: root)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
