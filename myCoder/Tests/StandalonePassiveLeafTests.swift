import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Independent mounted coverage with explicit synthetic appearance and
/// display settings. The code disclosure scenario invokes its own real Button
/// action via a public PrimitiveButtonStyle configuration, not an AX action
/// or system input. The numbering scenario tests geometry. Existing full
/// QA/AX suites remain unchanged. Opt in for native window layout.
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

    @MainActor @Observable
    fileprivate final class DisclosureFixture {
        let store = ChatSpoilerStore()
        var firstCode = StandalonePassiveLeafTests.code
        var revision = 0
        var heights: [Int: [Int: CGFloat]] = [:]
        @ObservationIgnored var configurations: [Int: [Int: PrimitiveButtonStyleConfiguration]] = [:]
        @ObservationIgnored var leafMounts: [Int: [Int: Int]] = [:]

        var markdown: String {
            "```swift\n\(firstCode)\n```\n```swift\n\(StandalonePassiveLeafTests.code)\n```"
        }

        var laidOut: (first: CGFloat, second: CGFloat)? {
            guard let first = heights[revision]?[0], first > 0,
                  let second = heights[revision]?[1], second > 0 else { return nil }
            return (first, second)
        }
    }

    @Test("Mounted code disclosure actions stay independent after native scrolling, append and remount")
    func independentSavedDisclosureSurvivesScrollAndAppend() async throws {
        let fixture = DisclosureFixture()
        let mount = Mount(DisclosureSample(fixture: fixture))
        defer {
            mount.close()
            // The captured configuration retains its own mounted action.
            // Never keep it beyond the lifetime of the synthetic fixture.
            fixture.configurations.removeAll()
        }
        let closed = try await wait(in: mount, "Both closed leaves and their buttons must mount") {
            guard fixture.configurations[0]?.count == 2, fixture.leafMounts[0]?.count == 2 else {
                return nil as (first: CGFloat, second: CGFloat)?
            }
            return fixture.laidOut
        }
        let initialMounts = try #require(fixture.leafMounts[0])
        try #require(wideScrolls(in: mount.host).isEmpty)

        let first = CodeBlockSpoilerView.spoilerID(textPartID: Self.fixturePart, segmentIndex: 0)
        let second = CodeBlockSpoilerView.spoilerID(textPartID: Self.fixturePart, segmentIndex: 1)
        try #require(first != second)
        // Check the optional-store cases separately. The main scenario
        // below invokes the mounted header's actual Button action.
        let anonymous = CodeBlockSpoilerView.toggleDisclosure(
            current: false, store: fixture.store, spoilerID: nil
        )
        #expect(anonymous)
        let stateless = CodeBlockSpoilerView.toggleDisclosure(current: true, store: nil, spoilerID: first)
        #expect(!stateless)
        try #require(fixture.store.values.isEmpty)

        do {
            let firstButton = try #require(fixture.configurations[0]?[0])
            firstButton.trigger()
        }
        let opened = try await wait(in: mount, "Only the first existing leaf must open from its button action") {
            guard let pair = fixture.laidOut, pair.first > closed.first + 20,
                  abs(pair.second - closed.second) < 2,
                  wideScrolls(in: mount.host).count == 1 else { return nil as (first: CGFloat, second: CGFloat)? }
            return pair
        }
        #expect(fixture.store.values == [first: true])
        try #require(fixture.revision == 0 && fixture.leafMounts[0] == initialMounts,
                     "The original mounted leaves must change state without being recreated")

        let outer = try #require(scrolls(in: mount.host).first {
            guard let document = $0.documentView else { return false }
            return document.frame.height > $0.contentView.bounds.height + 400
        })
        let clip = outer.contentView
        let origin = clip.bounds.origin
        let document = try #require(outer.documentView)
        let start = document.bounds.minY
        let end = document.bounds.maxY - clip.bounds.height
        let away = abs(origin.y - start) < abs(origin.y - end) ? end : start
        clip.scroll(to: NSPoint(x: origin.x, y: away))
        outer.reflectScrolledClipView(clip)
        try #require(abs(clip.bounds.minY - origin.y) > 400)
        await Task.yield()
        clip.scroll(to: origin)
        outer.reflectScrolledClipView(clip)
        try #require(abs(clip.bounds.minY - origin.y) < 2)

        // Changing the actual code adds height to the open leaf on the
        // existing identity; a separate remount must then restore the same
        // choice without relying on retained SwiftUI State.
        fixture.firstCode += "\n" + (0..<6).map { "let syntheticAppend\($0) = \($0)" }.joined(separator: "\n")
        let appended = try await wait(in: mount, "Appended lines must lay out only in the open leaf") {
            guard let pair = fixture.laidOut, pair.first > opened.first + 24,
                  abs(pair.second - closed.second) < 2,
                  wideScrolls(in: mount.host).count == 1 else { return nil as (first: CGFloat, second: CGFloat)? }
            return pair
        }
        try #require(fixture.revision == 0)
        fixture.configurations.removeValue(forKey: 0)
        fixture.revision += 1
        _ = try await wait(in: mount, "A new view must restore the appended open leaf") {
            guard let pair = fixture.laidOut, abs(pair.first - appended.first) < 2,
                  abs(pair.second - closed.second) < 2,
                  fixture.configurations[1]?.count == 2,
                  fixture.leafMounts[1]?.count == 2 else { return nil as Bool? }
            return wideScrolls(in: mount.host).count == 1 ? true : nil
        }
        #expect(fixture.store.values == [first: true])
        let remounted = try #require(fixture.leafMounts[1])

        // Invoke the new mount's own configurations, never an old action.
        // Close the first leaf before opening the second: each transition
        // is independently observable on the same mounted view identities.
        let remountedFirst = try #require(fixture.configurations[1]?[0])
        remountedFirst.trigger()
        _ = try await wait(in: mount, "Closing the first leaf must leave both collapsed") {
            guard let pair = fixture.laidOut, abs(pair.first - closed.first) < 2,
                  abs(pair.second - closed.second) < 2 else { return nil as Bool? }
            return wideScrolls(in: mount.host).isEmpty ? true : nil
        }
        #expect(fixture.store.values == [first: false])
        try #require(fixture.revision == 1 && fixture.leafMounts[1] == remounted)

        let remountedSecond = try #require(fixture.configurations[1]?[1])
        remountedSecond.trigger()
        _ = try await wait(in: mount, "Only the second existing leaf must now open") {
            guard let pair = fixture.laidOut, abs(pair.first - closed.first) < 2,
                  pair.second > closed.second + 20 else { return nil as Bool? }
            return wideScrolls(in: mount.host).count == 1 ? true : nil
        }
        #expect(fixture.store.values == [first: false, second: true])
        #expect(fixture.revision == 1 && fixture.leafMounts[1] == remounted)
    }

    private static let fixturePart = "standalone-passive-duplicate-fences"

    private struct DisclosureSample: View {
        @Bindable var fixture: DisclosureFixture

        var body: some View {
            let revision = fixture.revision
            let segments = Array(MessageRowMarkdownLogic.segments(from: fixture.markdown).enumerated())
            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    ForEach(segments, id: \.offset) { index, segment in
                        if case let .code(language, text) = segment {
                            CodeBlockSpoilerView(
                                language: language, code: text, spoilers: fixture.store,
                                spoilerID: CodeBlockSpoilerView.spoilerID(textPartID: fixturePart, segmentIndex: index),
                                appearance: appearance,
                                captureDisclosureConfiguration: { configuration in
                                    fixture.configurations[revision, default: [:]][index] = configuration
                                }
                            )
                            .onAppear {
                                fixture.leafMounts[revision, default: [:]][index, default: 0] += 1
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                fixture.heights[revision, default: [:]][index] = height
                            }
                        }
                    }
                    .id(revision)
                    Color.clear.frame(height: 1_200)
                }
                .padding(12)
            }
            .environment(\.codeDisplaySettings, CodeDisplaySettings(showLineNumbers: false, wrapLongLines: false))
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

    private func scrolls(in root: NSView) -> [NSScrollView] {
        let here = (root as? NSScrollView).map { [$0] } ?? []
        return here + root.subviews.flatMap { scrolls(in: $0) }
    }

    private func wideScrolls(in root: NSView) -> [NSScrollView] {
        scrolls(in: root).filter { scroll in
            guard let document = scroll.documentView, scroll.contentView.bounds.width > 50 else { return false }
            return document.frame.width > scroll.contentView.bounds.width + 30
        }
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
