import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Mounts the real display controls with only in-memory fixture state. No
/// AppState, database, generation, pasteboard, system input or VoiceOver
/// changes. Production SwiftUI reads its appearance defaults on first render,
/// so require the same dedicated login as the other mounted QA suites.
@MainActor
@Suite("Mounted code display and settings", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_CODE_UI"] == "1"))
struct NativeCodeDisplaySettingsTests {
    private static let firstLine = "// " + String(repeating: "syntheticWideWord ", count: 16)
    private static let code = firstLine + "\nlet right = 2\nlet last = 3"
    private static let fence = "```swift\n\(code)\n```"
    private static let streamedLine = "let fixtureStreamedTail = 4"
    private static let toggleTitle = "Fixture line numbers"
    private static let numberTitle = "Fixture numeric value"

    @MainActor @Observable
    fileprivate final class Fixture {
        var numbers = false
        var number = 4
        var markdown = NativeCodeDisplaySettingsTests.fence + "\n" + NativeCodeDisplaySettingsTests.fence
        var revision = 0
        var renderedRevision: Int? = nil
        var codeHeight: CGFloat = 0
        var controlPressed = false
    }

    @Test("An actual disclosure stays independent after native scrolling and a fresh streamed mount")
    func independentDisclosure() async throws {
        try NativeMountedQATestHost.requireIsolated()
        let fixture = Fixture()
        let store = ChatSpoilerStore()
        let mount = Mount(DisclosureSample(fixture: fixture, store: store))
        defer { mount.close() }
        try await pressPositiveControl(mount, fixture)
        let headers = try await wait("Two real disclosure buttons were not exposed", in: mount) {
            let buttons = nodes(in: mount.host).filter {
                $0.accessibilityRole() == .button && $0.accessibilityIdentifier() == "chatCodeBlockDisclosure"
            }
            return buttons.count == 2 ? buttons : nil
        }.sorted { $0.accessibilityFrame().midY > $1.accessibilityFrame().midY }
        try #require(headers[0].accessibilityFrame().minY > headers[1].accessibilityFrame().minY)
        #expect(store.values.isEmpty)
        #expect(wideDocuments(in: mount.host).isEmpty)
        try #require(headers[0].accessibilityPerformPress(), "Press the real disclosure, not its store")

        let first = CodeBlockSpoilerView.spoilerID(textPartID: "fixture-part", segmentIndex: 0)
        let second = CodeBlockSpoilerView.spoilerID(textPartID: "fixture-part", segmentIndex: 1)
        _ = try await wait("Exactly one disclosure must render", in: mount) {
            wideDocuments(in: mount.host).count == 1 ? true : nil
        }
        #expect(store.values == [first: true])

        let scroll = try #require(scrollViews(in: mount.host).first {
            guard let document = $0.documentView else { return false }
            return document.frame.height > $0.contentView.bounds.height + 400
        })
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let bottom = try #require(scroll.documentView?.bounds.maxY) - clip.bounds.height
        let top = try #require(scroll.documentView?.bounds.minY)
        let distant = abs(origin.y - top) < abs(origin.y - bottom) ? bottom : top
        clip.scroll(to: NSPoint(x: origin.x, y: distant))
        scroll.reflectScrolledClipView(clip)
        #expect(abs(clip.bounds.minY - origin.y) > 400, "Actually leave the old viewport")
        await Task.yield()
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        #expect(abs(clip.bounds.minY - origin.y) < 2, "Return to the original viewport")

        // A new view identity forces reconstruction, even if a particular
        // SwiftUI version retained the lazy row while it was off-screen.
        fixture.markdown = "```swift\n\(Self.code)\n\(Self.streamedLine)\n```\n" + Self.fence
        fixture.revision += 1
        _ = try await wait("The reconstructed open block does not render the new streamed line", in: mount) {
            let documents = wideDocuments(in: mount.host)
            guard fixture.renderedRevision == fixture.revision, documents.count == 1,
                  let document = documents.first?.documentView else { return nil as Bool? }
            return nodes(in: document).contains { hasText($0, containing: Self.streamedLine) } ? true : nil
        }
        #expect(store.userValue(for: first) == true)
        #expect(store.userValue(for: second) == nil)
    }

    @Test("The same long code wraps without numbering and scrolls with exactly three gutter labels")
    func numberingChangesNativeLayout() async throws {
        try NativeMountedQATestHost.requireIsolated()
        let fixture = Fixture()
        let mount = Mount(NumberingSample(fixture: fixture))
        defer { mount.close() }
        // Establish a laid-out baseline before claiming absence of scrolling.
        try await pressPositiveControl(mount, fixture)
        let off = try await element(in: mount, role: .checkBox, label: Self.toggleTitle)
        try #require(number(off) == 0 && !fixture.numbers)
        let wrappedHeight = try await wait("The unnumbered code did not lay out", in: mount) {
            fixture.codeHeight > 35 ? fixture.codeHeight : nil
        }
        #expect(wideDocuments(in: mount.host).isEmpty)

        try #require(off.accessibilityPerformPress(), "Use the actual settings toggle")
        let scroll = try await wait("Numbered code does not mount a horizontal scroll view", in: mount) {
            let wide = wideDocuments(in: mount.host)
            let turnedOn = nodes(in: mount.host).contains {
                isSwitch($0, label: Self.toggleTitle) && number($0) == 1
            }
            guard fixture.numbers, turnedOn, fixture.codeHeight + 15 < wrappedHeight,
                  wide.count == 1 else { return nil as NSScrollView? }
            return wide.first
        }
        let gutter = try await wait("Numbered code does not expose its gutter", in: mount) {
            nodes(in: mount.host).first { $0.accessibilityIdentifier() == "chatCodeLineNumberGutter" }
        }
        let visibleLabels = (gutter.accessibilityValue() as? String) ?? gutter.accessibilityLabel()
        #expect(visibleLabels == "1\n2\n3")
        #expect(fixture.codeHeight + 15 < wrappedHeight)
        let clip = scroll.contentView
        let initialX = clip.bounds.minX
        clip.scroll(to: NSPoint(x: initialX + 60, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        #expect(clip.bounds.minX > initialX + 30, "The wide code really scrolls inside its viewport")

        let on = try await element(in: mount, role: .checkBox, label: Self.toggleTitle)
        try #require(number(on) == 1 && fixture.numbers)
        try #require(on.accessibilityPerformPress())
        _ = try await wait("Unnumbered code still scrolls horizontally", in: mount) {
            let turnedOff = nodes(in: mount.host).contains {
                isSwitch($0, label: Self.toggleTitle) && number($0) == 0
            }
            return !fixture.numbers && turnedOff && wideDocuments(in: mount.host).isEmpty
                && abs(fixture.codeHeight - wrappedHeight) < 2 ? true : nil
        }
        #expect(!nodes(in: mount.host).contains { $0.accessibilityIdentifier() == "chatCodeLineNumberGutter" })
    }

    @Test("Mounted settings expose labels, live values and distinct working step buttons")
    func settingsAccessibility() async throws {
        try NativeMountedQATestHost.requireIsolated()
        let fixture = Fixture()
        let mount = Mount(NumberingSample(fixture: fixture))
        defer { mount.close() }
        try await pressPositiveControl(mount, fixture)

        let toggle = try await element(in: mount, role: .checkBox, label: Self.toggleTitle)
        #expect(number(toggle) == 0)
        try #require(toggle.accessibilityPerformPress())
        _ = try await wait("Toggle AX value did not reflect its binding", in: mount) {
            nodes(in: mount.host).first {
                isSwitch($0, label: Self.toggleTitle) && number($0) == 1 && fixture.numbers
            }
        }

        let field = try await element(in: mount, role: .textField, label: Self.numberTitle)
        #expect(number(field) == 4)
        let decrease = String(format: L.t(.settingsNumberDecreaseAccessibility), Self.numberTitle)
        let increase = String(format: L.t(.settingsNumberIncreaseAccessibility), Self.numberTitle)
        try #require(decrease != increase)
        let plus = try await element(in: mount, role: .button, label: increase)
        try #require(plus.accessibilityPerformPress())
        try await checkNumber(5, in: mount, fixture: fixture)
        let minus = try await element(in: mount, role: .button, label: decrease)
        try #require(minus.accessibilityPerformPress())
        try await checkNumber(4, in: mount, fixture: fixture)
    }

    private struct DisclosureSample: View {
        @Bindable var fixture: Fixture
        let store: ChatSpoilerStore

        var body: some View {
            let revision = fixture.revision
            VStack {
                ControlButton(fixture: fixture)
                ScrollView(.vertical) {
                    LazyVStack {
                        MessageRowMarkdownView(
                            segments: MessageRowMarkdownLogic.segments(from: fixture.markdown),
                            textPartID: "fixture-part", spoilers: store
                        )
                        .onAppear { fixture.renderedRevision = revision }
                        .id(revision)
                        Color.clear.frame(height: 1_200)
                    }
                }
                .environment(\.codeDisplaySettings, CodeDisplaySettings(showLineNumbers: false, wrapLongLines: false))
            }
        }
    }

    private struct NumberingSample: View {
        @Bindable var fixture: Fixture

        var body: some View {
            VStack {
                ControlButton(fixture: fixture)
                SettingsToggleRow(
                    title: toggleTitle,
                    description: L.t(AppLocalizationKey.locDisplayLineNumbersCodePreviews),
                    isOn: $fixture.numbers
                )
                SettingsNumberRow(title: numberTitle, value: $fixture.number, range: 1...7)
                CodeBlockSpoilerView(language: "swift", code: code, startsExpanded: true)
                    .environment(\.codeDisplaySettings,
                                  CodeDisplaySettings(showLineNumbers: fixture.numbers, wrapLongLines: true))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fixture.codeHeight = $0 }
            }
            .padding(12)
        }
    }

    private struct ControlButton: View {
        let fixture: Fixture
        var body: some View { Button("QA positive control") { fixture.controlPressed = true } }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ view: V) {
            _ = NSApplication.shared
            // No app focus or system input: actions target only elements
            // traversed from this off-screen window's own hosting view.
            let frame = NSRect(x: -20_000, y: -20_000, width: 420, height: 540)
            host = NSHostingView(rootView: view)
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

    private func wait<T>(_ failure: String, in mount: Mount, _ sample: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let result = sample() { return result }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return try #require(sample(), Comment(rawValue: failure))
    }

    private func pressPositiveControl(_ mount: Mount, _ fixture: Fixture) async throws {
        let control = try await element(in: mount, role: .button, label: "QA positive control")
        try #require(control.accessibilityPerformPress(), "Fixture must support actions, not only AX reads")
        _ = try await wait("Positive control did not receive the action", in: mount) {
            fixture.controlPressed ? true : nil
        }
    }

    private func checkNumber(_ target: Int, in mount: Mount, fixture: Fixture) async throws {
        _ = try await wait("Numeric AX value did not match the binding", in: mount) {
            nodes(in: mount.host).first {
                $0.accessibilityRole() == .textField && $0.accessibilityLabel() == Self.numberTitle
                    && number($0) == target && fixture.number == target
            }
        }
    }

    private func element(in mount: Mount, role: NSAccessibility.Role, label: String) async throws
        -> any NSAccessibilityProtocol {
        try await wait("No \(role.rawValue) element labelled \(label) in the fixture", in: mount) {
            nodes(in: mount.host).first {
                if role == .checkBox { return isSwitch($0, label: label) }
                return $0.accessibilityRole() == role && $0.accessibilityLabel() == label
            }
        }
    }

    private func isSwitch(_ node: any NSAccessibilityProtocol, label: String) -> Bool {
        (node.accessibilityRole() == .checkBox || node.accessibilityRole()?.rawValue == "AXSwitch")
            && node.accessibilityLabel() == label
    }

    private func hasText(_ node: any NSAccessibilityProtocol, containing fragment: String) -> Bool {
        let value = node.accessibilityValue()
        return node.accessibilityLabel()?.contains(fragment) == true
            || (value as? String)?.contains(fragment) == true
            || (value as? NSAttributedString)?.string.contains(fragment) == true
    }

    private func number(_ node: any NSAccessibilityProtocol) -> Int? {
        let value = node.accessibilityValue()
        return (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
    }

    private func nodes(in root: NSView) -> [any NSAccessibilityProtocol] {
        var pending: [Any] = [root]
        var visited: Set<ObjectIdentifier> = []
        var result: [any NSAccessibilityProtocol] = []
        while let child = pending.popLast(), result.count < 500 {
            guard let node = child as? any NSAccessibilityProtocol,
                  visited.insert(ObjectIdentifier(node)).inserted else { continue }
            result.append(node)
            pending.append(contentsOf: node.accessibilityChildren() ?? [])
            if let view = child as? NSView { pending.append(contentsOf: view.subviews) }
        }
        return result
    }

    private func scrollViews(in root: NSView) -> [NSScrollView] {
        let current: [NSScrollView] = (root as? NSScrollView).map { [$0] } ?? []
        return current + root.subviews.flatMap { scrollViews(in: $0) }
    }

    private func wideDocuments(in root: NSView) -> [NSScrollView] {
        scrollViews(in: root).filter { scroll in
            guard let document = scroll.documentView else { return false }
            return document.frame.width > scroll.contentView.bounds.width + 30
                && scroll.contentView.bounds.width > 50
        }
    }
}
