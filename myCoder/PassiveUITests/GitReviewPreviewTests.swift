#if DEBUG
import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderUI

@MainActor
private final class ReviewPreviewOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ReviewPreviewProbe {
    let initialVisit = UUID()
    var visit: UUID
    var action: PrimitiveButtonStyleConfiguration?
    var enabled = false
    var drafts: [String] = []
    var closed = 0
    init() { visit = initialVisit }
}

@MainActor
@Suite("Git review read-only preview and explicit draft", .serialized, .timeLimit(.minutes(1)))
struct GitReviewPreviewTests {
    @Test("Only fixed read-only Git argument vectors, names rather than untracked bodies, bounded redaction")
    func readOnlyPreview() throws {
        let path = "/synthetic/review"
        var resolutions: [String] = []
        var calls: [[String]] = []
        let prefix = ["--no-optional-locks"]
        let flags = ["--no-ext-diff", "--no-textconv", "--no-color", "--"]
        let status = prefix + ["status", "--porcelain", "--untracked-files=normal"]
        let staged = prefix + ["diff", "--cached"] + flags
        let working = prefix + ["diff"] + flags
        let latest = prefix + ["show", "--format=short"] + flags
        let syntheticSecret = "fixture0123456789"
        let payload = try GitCommandReviewSheet.readOnlyPreview(path, resolve: { offered in
            resolutions.append(offered)
            return path
        }, read: { arguments, root in
            #expect(root == path)
            calls.append(arguments)
            if arguments == status { return " M tracked.swift\n?? untracked.swift" }
            if arguments == staged { return "staged token=" + syntheticSecret }
            if arguments == working { return String(repeating: "x", count: 50_000) }
            Issue.record("Unexpected argument vector")
            return ""
        })
        #expect(resolutions == [path])
        #expect(calls == [status, staged, working])
        #expect(payload.contains("?? untracked.swift") && payload.contains("token=…[masked]"))
        #expect(!payload.contains(syntheticSecret))
        #expect(payload.count == 48_002 && payload.hasSuffix("\n…"))
        calls.removeAll()
        let clean = try GitCommandReviewSheet.readOnlyPreview(path, resolve: { $0 }, read: { arguments, _ in
            calls.append(arguments)
            return arguments == status ? "" : "synthetic clean change"
        })
        #expect(calls == [status, latest])
        #expect(clean == "synthetic clean change")
    }

    @Test("Same-path successor and canonical-equivalent spelling cannot reuse a review receipt")
    func exactPreviewIdentity() {
        let first = UUID()
        let samePath = "/synthetic/Caf\u{00E9}"
        let alternate = "/synthetic/Cafe\u{0301}"
        let receipt = GitReviewPreviewIdentity(requestID: first, path: samePath)
        #expect(receipt == GitReviewPreviewIdentity(requestID: first, path: samePath))
        #expect(receipt != GitReviewPreviewIdentity(requestID: UUID(), path: samePath))
        #expect(receipt != GitReviewPreviewIdentity(requestID: first, path: alternate))
    }

    @Test("Real mounted review selection prepares only an explicit, current draft",
          .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
            && ProcessInfo.processInfo.environment["MYCODER_NATIVE_GIT_REVIEW_FIXTURE"] == "1"),
          arguments: [false, true])
    func mountedDraft(stale: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let probe = ReviewPreviewProbe()
        let path = "/synthetic/review"
        let diff = "diff --git a/fixture.swift b/fixture.swift\n+ one synthetic line"
        var surface = GitReviewPreviewSurface(path: path, requestID: probe.initialVisit, title: "Review changes", closeTitle: "Close",
            askTitle: "Prepare review request", isCurrent: { probe.visit == probe.initialVisit },
            close: { probe.closed += 1 }, prepareDraft: { probe.drafts.append($0) },
            load: { offered in
                guard offered == path else { throw CocoaError(.fileReadUnknown) }
                return diff
            })
        surface.mountedFixture = { enabled, action in
            probe.enabled = enabled
            probe.action = action
        }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
                          y: (screens.map(\.minY).min() ?? 0) - 1200, width: 650, height: 480)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = ReviewPreviewOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: surface)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            probe.action = nil
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(!window.canBecomeKey && !window.isKeyWindow && !window.isMainWindow
            && NSApp.keyWindow === previousKey && window.alphaValue == 0
            && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        for _ in 0..<120 {
            if probe.enabled, probe.action != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(probe.enabled)
        let selection = try #require(probe.action)
        #expect(probe.drafts.isEmpty && probe.closed == 0)
        if stale { probe.visit = UUID() } // Replacement of the request, even at the same path.
        selection.trigger()
        if stale {
            #expect(probe.drafts.isEmpty)
        } else {
            #expect(probe.drafts == ["Review the following Git changes. Identify regressions with file and line references. Do not edit or publish anything.\n\n" + diff])
        }
        #expect(probe.closed == 0 && !window.isKeyWindow && NSApp.keyWindow === previousKey)
    }
}
#endif
