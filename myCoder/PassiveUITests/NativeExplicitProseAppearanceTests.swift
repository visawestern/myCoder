import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Two exact, independently mounted production rows use only their owner
/// supplied palette. The same native text traverses both actual render caches.
@MainActor
@Suite("Native explicit sibling prose appearance", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_PROSE_APPEARANCE"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeExplicitProseAppearanceTests {
    @Test("Equal prose in simultaneous paper and dark rows uses exactly its own prewarmed attributed key")
    func independentActualRowsAndPrewarm() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        _ = NSApplication.shared
        let text = "Synthetic independent palette " + UUID().uuidString
        let root = "/synthetic/owned-prose"
        let variants = [AppTheme.paper, .midnight].map {
            PassiveRenderAppearance(theme: $0, language: .english)
        }
        let settings = CodeDisplaySettings()
        let message = Message(id: "exact-two-appearance", role: .assistant, content: text, isFinished: true)
        var expected: [AppTheme: (key: MarkdownAttributedStringBuilder.RenderKey, attributed: NSAttributedString)] = [:]
        for appearance in variants {
            let color = appearance.color(\.textPrimary)
            let built = MarkdownAttributedStringBuilder.prewarm(texts: [text], fontSize: 14, textColor: color,
                projectRoot: root, codeSettings: settings, isLightInterface: appearance.theme.isLight,
                threshold: 0, appThemeOverride: appearance.theme)
            #expect(built == 1)
            let item = MarkdownAttributedStringBuilder.cachedBuildWithKey(text: text, fontSize: 14,
                textColor: color, projectRoot: root, codeSettings: settings, isLightInterface: appearance.theme.isLight,
                appThemeOverride: appearance.theme)
            expected[appearance.theme] = (item.key, item.attributed)
        }
        let a = try #require(expected[.paper])
        let b = try #require(expected[.midnight])
        #expect(a.key != b.key && a.key.textColorRGBA != b.key.textColorRGBA && a.attributed !== b.attributed)
        let paperRow = MessageRow(message: message, appearance: variants[0])
        let midnightRow = MessageRow(message: message, theme: .paper, appearance: variants[1])
        #expect(paperRow.theme == .paper && midnightRow.theme == .midnight && paperRow != midnightRow)
        #expect(MessageRow(message: message, theme: .dark).theme == .dark)
        let mount = try Mount(message: message, root: root, variants: variants)
        defer { mount.close() }
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.layout()
            let texts = nativeTextViews(in: mount.host).filter { $0.string == text && $0.window === mount.window }
            if texts.count == 2 {
                let stable = try texts.map { view in try #require(view.renderPoolKey) }
                if Set(stable.map(\.appTheme)) == Set(variants.map(\.theme)) {
                    for view in texts {
                        let key = try #require(view.renderPoolKey)
                        let prewarmed = try #require(expected[key.appTheme])
                        #expect(key == prewarmed.key)
                        #expect(view.renderedAttributed === prewarmed.attributed)
                        let actual = try #require(view.textStorage?.attribute(.foregroundColor,
                            at: 0, effectiveRange: nil) as? NSColor)
                        let intended = try #require(prewarmed.attributed.attribute(.foregroundColor,
                            at: 0, effectiveRange: nil) as? NSColor)
                        #expect(actual == intended)
                    }
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        Issue.record("Both independently themed native prose views did not mount")
    }

    private func nativeTextViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { nativeTextViews(in: $0) }
    }

    private struct Surface: View {
        let message: Message
        let root: String
        let variants: [PassiveRenderAppearance]

        var body: some View {
            VStack {
                ForEach(variants, id: \.theme) { appearance in
                    MessageRow(message: message, projectRoot: root, appearance: appearance)
                        .equatable()
                        .environment(\.colorScheme, appearance.theme.isLight ? .dark : .light)
                }
            }
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .frame(width: 520, height: 240)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init(message: Message, root: String, variants: [PassiveRenderAppearance]) throws {
            let screens = NSScreen.screens
            let right = try #require(screens.map { $0.frame.maxX }.max())
            let previousKey = NSApp.keyWindow
            let frame = NSRect(x: right + 2_000, y: 2_000, width: 520, height: 240)
            host = NSHostingView(rootView: Surface(message: message, root: root, variants: variants))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isKeyWindow && !window.isMainWindow && NSApp.keyWindow === previousKey)
            } catch {
                close()
                throw error
            }
        }

        func layout() {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
