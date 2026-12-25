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
    var opened = false
    var height: CGFloat = 0
    @ObservationIgnored var detailsAction: PrimitiveButtonStyleConfiguration?
    @ObservationIgnored var actionCount = 0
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

    private struct CaptureStyle: PrimitiveButtonStyle {
        let fixture: MessageSendInfoDisclosureFixture
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { fixture.detailsAction = configuration }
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
                    MessageSendInfoFooterContent(info: fixture.info, language: .english,
                        palette: palette, style: CaptureStyle(fixture: fixture), onOpen: {
                            fixture.actionCount += 1
                            fixture.opened = true
                        })
                    if fixture.opened {
                        MessageSendInfoCardContent(info: fixture.info, language: .english, palette: palette)
                    }
                }
                .frame(width: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fixture.height = $0 }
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
