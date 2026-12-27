import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Native positive receipt integration for a genuinely approved pinned
/// Kotlin/coroutines edition. Never opens a visible window, makes the window
/// key, invokes the save panel or executes a reference guide.
@MainActor
@Suite("Offscreen positive approved Apache edition disclosure", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeApprovedApacheLegalDisclosureTests {
    @Test("Actual selected coroutine guide opens complete license and NOTICE export controls offscreen")
    func selectedCoroutineDisclosure() async throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let pack = try VersionedReviewedReferencePack.bundledEditions(packID: "reviewed-reference-pack-034")
        let row = try #require(pack.first(where: { $0.sourceOrigin == "github:Kotlin/kotlinx.coroutines" }))
        guard case .reviewedBody(_, let digest) = row.content else {
            Issue.record("Expected reviewed body")
            return
        }
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let inserted = try db.importReviewedSkillEditions([row], expectedGeneration: generation)
        let id = try #require(inserted.first?.editionID)
        let body = try #require(try db.readVersionedSkillEditionBody(guideID: row.guideID,
            editionID: id, expectedDigest: digest, expectedGeneration: generation))
        let legal = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: body)
        #expect(legal.map(\.id) == ["kotlinx-coroutines-apache-2-0", "kotlinx-coroutines-apache-notice"])
        #expect(legal.map { $0.utf8.count } == [11_398, 452])
        let capture = Capture()
        let palette = SkillCatalogReferencePalette(textPrimary: .white, textSecondary: .gray,
            textMuted: .gray, surface: .black, border: .white)
        let component = IndexedSkillLegalArtifactsDisclosure(bodyReceipt: body, language: .english, palette: palette)
        let frame = NSRect(x: -20_000, y: -20_000, width: 680, height: 800)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        let host = NSHostingView(rootView: component.frame(width: frame.width).buttonStyle(CaptureStyle(capture: capture)))
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0)
        try #require(!NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }))
        try await waitForButtons(1, capture: capture, window: window)
        let open = try #require(capture.actions.values.first)
        open.trigger()
        // The actual asynchronous disclosure mounts two export controls
        // (license and NOTICE), while its original toggle remains mounted.
        try await waitForButtons(3, capture: capture, window: window)
        for receipt in legal {
            let document = ReviewedLegalTextDocument(bytes: receipt.utf8)
            #expect(document.exactFileWrapper().regularFileContents == receipt.utf8)
            #expect(Data(receipt.text.utf8) == receipt.utf8)
        }
        #expect(!window.isKeyWindow && window.alphaValue == 0)
    }

    @MainActor
    private final class Capture {
        var actions: [UUID: PrimitiveButtonStyleConfiguration] = [:]
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let capture: Capture
        func makeBody(configuration: Configuration) -> some View {
            CapturedLabel(configuration: configuration, capture: capture)
        }
    }

    private struct CapturedLabel: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let capture: Capture
        @State private var identity = UUID()
        var body: some View {
            configuration.label
                .onAppear { capture.actions[identity] = configuration }
                .onDisappear { _ = capture.actions.removeValue(forKey: identity) }
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func waitForButtons(_ count: Int, capture: Capture, window: NSWindow) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if capture.actions.count == count { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        try #require(capture.actions.count == count)
    }
}
