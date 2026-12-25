import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderUI

@MainActor @Observable
fileprivate final class MessageSendInfoDisclosureFixture {
    let info = MessageSendInfo(sentAt: Date(timeIntervalSince1970: 300_000_000_000))
    let language: AppLanguage
    var width: CGFloat = 420
    var opened = false
    var size: CGSize = .zero
    var labelFrame: CGRect = .zero
    var height: CGFloat { size.height }
    @ObservationIgnored var detailsAction: PrimitiveButtonStyleConfiguration?
    @ObservationIgnored var actionCount = 0

    init(language: AppLanguage = .english) {
        self.language = language
    }
}

/// An actual mounted timestamp-only sender footer and its same details-card
/// content. The fixture opens the content via the real Button configuration;
/// this does not exercise a system popover, active message or user profile.
@MainActor
@Suite("Mounted saved send metadata disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeMessageSendInfoDisclosureTests {
    @Test("Timestamp-only record has a real detail button despite an invalid date")
    func opensTimestampOnlyRecord() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = MessageSendInfoDisclosureFixture()
        let mount = Mount(Probe(fixture: fixture))
        defer {
            fixture.detailsAction = nil
            mount.close()
        }
        try await wait(mount) { fixture.detailsAction != nil && fixture.height > 4 }
        let closed = fixture.height
        #expect(!fixture.opened && fixture.actionCount == 0)
        #expect(fixture.info.providerID == nil && fixture.info.modelID == nil)
        #expect(fixture.info.temperature == nil && fixture.info.topP == nil && fixture.info.maxTokens == nil)
        let display = MessageSendMetadataDisplay(sentAt: fixture.info.sentAt)
        #expect(display.recordedDate == nil)
        #expect(display.timeLabel(language: .english) == "Send metadata time not recorded")

        let action = try #require(fixture.detailsAction)
        action.trigger()
        try await wait(mount) { fixture.opened && fixture.height > closed + 80 }
        #expect(fixture.actionCount == 1)
        #expect(MessageSendMetadataDisplay.decimalParameter(fixture.info.temperature, language: .english) == "Not recorded")
        #expect(MessageSendMetadataDisplay.integerParameter(fixture.info.maxTokens, language: .english) == "Not recorded")
    }

    @Test("The real timestamp-only detail button retains its label allocation at 240pt in EN and RU")
    func narrowDetailButtonAllocation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        for (language, unknown) in [
            (AppLanguage.english, "Send metadata time not recorded"),
            (.russian, "Время отправки в метаданных не указано"),
        ] {
            let fixture = MessageSendInfoDisclosureFixture(language: language)
            let mount = Mount(Probe(fixture: fixture))
            defer {
                fixture.detailsAction = nil
                mount.close()
            }
            #expect(MessageSendMetadataDisplay(sentAt: fixture.info.sentAt).timeLabel(language: language) == unknown)
            let wide = try await measuredLabel(mount, fixture: fixture, width: 420)
            try #require(wide.width > 24 && wide.minX >= -1 && wide.maxX <= 421)
            fixture.width = 240
            let narrow = try await measuredLabel(mount, fixture: fixture, width: 240)
            // Measure the actual configured Button label's frame, not the
            // surrounding row or a separately measured string. This tests
            // geometric allocation and containment, not glyph/OCR or AX.
            #expect(narrow.width + 1 >= wide.width)
            #expect(abs(narrow.height - wide.height) <= 1)
            #expect(narrow.minX >= -1 && narrow.maxX <= 241)
            #expect(fixture.detailsAction != nil)

            fixture.width = 420
            let restored = try await measuredLabel(mount, fixture: fixture, width: 420)
            #expect(abs(restored.width - wide.width) <= 1 && abs(restored.height - wide.height) <= 1)
            #expect(!fixture.opened && fixture.actionCount == 0)
        }
    }

    private func measuredLabel(_ mount: Mount, fixture: MessageSendInfoDisclosureFixture,
                               width: CGFloat) async throws -> CGRect {
        let deadline = ContinuousClock.now + .seconds(4)
        var previous: CGRect?
        var stable = 0
        repeat {
            mount.window.contentView?.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            let frame = fixture.labelFrame
            if abs(fixture.size.width - width) <= 1, fixture.detailsAction != nil,
               frame.width > 0, frame.height > 0, frame.minX.isFinite, frame.maxX.isFinite {
                stable = previous == frame ? stable + 1 : 1
                previous = frame
                if stable >= 3 { return frame }
            } else {
                previous = nil
                stable = 0
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        Issue.record("The mounted metadata button did not settle at the requested width")
        throw CancellationError()
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let fixture: MessageSendInfoDisclosureFixture
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onAppear { fixture.detailsAction = configuration }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("synthetic-send-metadata-container"))
                } action: { fixture.labelFrame = $0 }
        }
    }

    private struct Probe: View {
        let fixture: MessageSendInfoDisclosureFixture
        private let palette = MessageSendInfoPalette(
            textPrimary: .white, textSecondary: .gray, textMuted: .gray,
            surfaceHover: .gray, border: .white, background: .black)

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    MessageSendInfoFooterContent(info: fixture.info, language: fixture.language,
                        palette: palette, style: CaptureStyle(fixture: fixture), onOpen: {
                            fixture.actionCount += 1
                            fixture.opened = true
                        })
                    if fixture.opened {
                        MessageSendInfoCardContent(info: fixture.info, language: fixture.language, palette: palette)
                    }
                }
                .frame(width: fixture.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .coordinateSpace(name: "synthetic-send-metadata-container")
                .onGeometryChange(for: CGSize.self) { $0.size } action: { fixture.size = $0 }
                Spacer(minLength: 0)
            }
            .padding(12)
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
        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 520, height: 900)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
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
