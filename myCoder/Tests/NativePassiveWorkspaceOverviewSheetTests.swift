import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderUI

/// Actual mounted sheet lifecycle with the production passive scene owner
/// and the same local SwiftUI binding used by SidebarView. The sheet body
/// is synthetic; no AppState, project/chat selection, app database, profile,
/// accessibility action or system input is involved.
@MainActor
@Suite("Passive workspace overview sheets", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_OVERVIEW_SHEET"] == "1"))
struct NativePassiveWorkspaceOverviewSheetTests {
    @Test("Two actual attached sheets open and dismiss independently")
    func independentlyMountedOverviewSheets() async throws {
        let first = Receipt(marker: "Fixture overview A")
        let second = Receipt(marker: "Fixture overview B")
        _ = NSApplication.shared
        let firstWindow = mount(OverviewProbe(receipt: first).modifier(WorkspaceSidebarSceneScope()), index: 0)
        let secondWindow = mount(OverviewProbe(receipt: second).modifier(WorkspaceSidebarSceneScope()), index: 1)
        defer {
            cleanup(firstWindow, receipt: first)
            cleanup(secondWindow, receipt: second)
        }

        try await wait(windows: [firstWindow, secondWindow], "Both fixture hosts must mount", diagnostics: {
            describe(first, in: firstWindow) + "\n" + describe(second, in: secondWindow)
        }) {
            first.owner != nil && second.owner != nil
        }
        let firstOwner = try #require(first.owner)
        let secondOwner = try #require(second.owner)
        try #require(firstOwner !== secondOwner)
        try #require(firstWindow.attachedSheet == nil && secondWindow.attachedSheet == nil)
        try #require(!firstOwner.showWorkspacesOverview && !secondOwner.showWorkspacesOverview)
        try #require(first.appearances == 0 && second.appearances == 0)

        // Invoke the real local header handler, never an event in another
        // process. Fail closed if this offscreen host cannot present sheets.
        firstOwner.openWorkspacesOverview()
        try await wait(windows: [firstWindow, secondWindow], "First fixture must have a real attached sheet", diagnostics: {
            describe(first, in: firstWindow) + "\n" + describe(second, in: secondWindow)
        }) {
            isPresented(first, in: firstWindow)
        }
        let firstSheet = try captureAttachedSheet(firstWindow)
        try #require(!secondOwner.showWorkspacesOverview && second.appearances == 0)
        try #require(secondWindow.attachedSheet == nil)

        // Positive control: both owners can present; the two AppKit sheets
        // must actually be associated with their own different parent windows.
        secondOwner.openWorkspacesOverview()
        try await wait(windows: [firstWindow, secondWindow], "Both real sheets must have distinct parents", diagnostics: {
            describe(first, in: firstWindow, originalSheet: firstSheet) + "\n" + describe(second, in: secondWindow)
        }) {
            isPresented(first, in: firstWindow) && isPresented(second, in: secondWindow)
        }
        let secondSheet = try captureAttachedSheet(secondWindow)
        try #require(firstSheet.identity != secondSheet.identity)
        try #require(firstSheet.matches(firstWindow.attachedSheet))
        try #require(firstWindow.attachedSheet?.sheetParent === firstWindow)
        try #require(secondSheet.matches(secondWindow.attachedSheet))
        try #require(secondWindow.attachedSheet?.sheetParent === secondWindow)
        try #require(first.appearances == 1 && second.appearances == 1)

        // The harmless content captures its actual public SwiftUI dismissal
        // action, as the real overview's close button does. Verify the
        // framework writes back to the bound owner rather than simulating it.
        try invokeCapturedDismiss(first)
        try await wait(windows: [firstWindow, secondWindow], "Dismissing A must detach only A and update its binding", diagnostics: {
            describe(first, in: firstWindow, originalSheet: firstSheet) + "\n"
                + describe(second, in: secondWindow, originalSheet: secondSheet)
        }) {
            didDismiss(first, in: firstWindow) && isPresented(second, in: secondWindow)
                && second.onDismissCount == 0 && second.dismissInvocations == 0
        }
        try #require(secondSheet.matches(secondWindow.attachedSheet))
        try #require(second.appearances == 1 && second.disappearances == 0)
        try #require(!firstOwner.showWorkspacesOverview)
        print("A01_SHEET_DISMISS_RECEIPT " + describe(first, in: firstWindow, originalSheet: firstSheet))

        try #require(firstWindow.attachedSheet == nil)
        closeFixture(firstWindow, receipt: first)
        try await wait(windows: [secondWindow], "Closing A must leave B's original sheet attached", diagnostics: {
            describe(first, in: firstWindow, originalSheet: firstSheet) + "\n"
                + describe(second, in: secondWindow, originalSheet: secondSheet)
        }) {
            first.didUnmount && isPresented(second, in: secondWindow)
                && secondSheet.matches(secondWindow.attachedSheet)
        }

        try invokeCapturedDismiss(second)
        try await wait(windows: [secondWindow], "B must also dismiss and clear its own binding", diagnostics: {
            describe(first, in: firstWindow, originalSheet: firstSheet) + "\n"
                + describe(second, in: secondWindow, originalSheet: secondSheet)
        }) {
            didDismiss(second, in: secondWindow) && !firstOwner.showWorkspacesOverview
                && firstWindow.attachedSheet == nil && first.onDismissCount == 1
        }
        try #require(!secondOwner.showWorkspacesOverview)
        print("A01_SHEET_DISMISS_RECEIPT " + describe(second, in: secondWindow, originalSheet: secondSheet))
    }

    @MainActor
    private final class Receipt {
        let marker: String
        var owner: WorkspaceSidebarPresentation?
        var presentedMarker: String?
        var appearances = 0
        var disappearances = 0
        // The concrete SwiftUI value, resolved inside the presented content.
        // Do not keep a closure that resolves Environment against View later.
        var dismissAction: DismissAction?
        var isPresentedAtCapture: Bool?
        var dismissInvocations = 0
        var onDismissCount = 0
        var didUnmount = false

        init(marker: String) { self.marker = marker }
    }

    @MainActor
    private struct OverviewProbe: View {
        @Environment(WorkspaceSidebarPresentation.self) private var presentation
        let receipt: Receipt

        var body: some View {
            @Bindable var scoped = presentation
            Text(verbatim: receipt.marker)
                .frame(width: 300, height: 160)
                .sheet(isPresented: $scoped.showWorkspacesOverview, onDismiss: {
                    receipt.onDismissCount += 1
                }) {
                    SheetProbe(receipt: receipt)
                }
                .onAppear { receipt.owner = presentation }
                .onDisappear { receipt.didUnmount = true }
        }
    }

    @MainActor
    private struct SheetProbe: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.isPresented) private var isPresented
        let receipt: Receipt

        var body: some View {
            Text(verbatim: receipt.marker)
                .frame(width: 200, height: 100)
                .onAppear {
                    receipt.appearances += 1
                    receipt.presentedMarker = receipt.marker
                    let action = dismiss
                    receipt.dismissAction = action
                    receipt.isPresentedAtCapture = isPresented
                }
                .onDisappear {
                    receipt.disappearances += 1
                    receipt.dismissAction = nil
                }
        }
    }

    /// Positive evidence requires both mounted SwiftUI content and an
    /// actual AppKit sheet attached to this exact fixture parent.
    private func isPresented(_ receipt: Receipt, in window: NSWindow) -> Bool {
        guard let sheet = window.attachedSheet else { return false }
        return sheet.sheetParent === window && receipt.owner?.showWorkspacesOverview == true
            && receipt.appearances > receipt.disappearances
            && receipt.presentedMarker == receipt.marker && receipt.dismissAction != nil
            && receipt.onDismissCount == 0 && receipt.dismissInvocations == 0
    }

    /// Closing a sheet is not the same as destroying its hosting view.
    /// The preceding diagnostic run of this exact fixture observed B's
    /// binding cleared, its native attachment gone, and onDismiss called
    /// once while onDisappear was still zero (original host still alive).
    /// Require the sheet lifecycle callback AND native detachment AND the
    /// real binding. Keep onDisappear in the receipt for diagnostics only;
    /// it is not a reliable sheet-close completion callback in this host.
    private func didDismiss(_ receipt: Receipt, in window: NSWindow) -> Bool {
        receipt.owner?.showWorkspacesOverview == false && window.attachedSheet == nil
            && receipt.onDismissCount == 1 && receipt.dismissInvocations == 1
            && receipt.appearances == 1
    }

    /// Consume the concrete captured action just as a close button invokes
    /// its own DismissAction. The test has no reason to retain the value
    /// across the dismissal animation. Clearing this synthetic receipt is
    /// NOT part of the close assertion: the real binding, lifecycle and
    /// AppKit attachment must still change independently.
    private func invokeCapturedDismiss(_ receipt: Receipt) throws {
        let action = try #require(receipt.dismissAction)
        receipt.dismissAction = nil
        receipt.dismissInvocations += 1
        action()
    }

    /// Keep identity evidence without holding the original native sheet
    /// alive over dismissal. Matching requires the original object itself,
    /// not just its address (which could be reused after deallocation).
    @MainActor
    private final class SheetIdentity {
        private weak var original: NSWindow?
        let identity: ObjectIdentifier

        init(_ sheet: NSWindow) {
            original = sheet
            identity = ObjectIdentifier(sheet)
        }

        var isAlive: Bool { original != nil }

        func matches(_ candidate: NSWindow?) -> Bool {
            guard let original, let candidate else { return false }
            return original === candidate
        }
    }

    private func captureAttachedSheet(_ window: NSWindow) throws -> SheetIdentity {
        let sheet = try #require(window.attachedSheet)
        return SheetIdentity(sheet)
    }

    /// Snapshot each independent condition before failure cleanup; no
    /// inference from the combined predicate and no system/user data.
    private func describe(_ receipt: Receipt, in window: NSWindow, originalSheet: SheetIdentity? = nil) -> String {
        let attachment = window.attachedSheet
        let sameAsOriginal: Bool? = originalSheet.map { $0.matches(attachment) }
        return [
            receipt.marker,
            "ownerBinding=\(String(describing: receipt.owner?.showWorkspacesOverview))",
            "attached=\(attachment != nil)",
            "sheetParentMatches=\(attachment?.sheetParent === window)",
            "sameOriginalAttachment=\(String(describing: sameAsOriginal))",
            "originalAttachmentAlive=\(String(describing: originalSheet?.isAlive))",
            "onAppear=\(receipt.appearances)",
            "onDisappear=\(receipt.disappearances)",
            "onDismiss=\(receipt.onDismissCount)",
            "presentedMarkerMatches=\(receipt.presentedMarker == receipt.marker)",
            "environmentIsPresentedAtCapture=\(String(describing: receipt.isPresentedAtCapture))",
            "capturedActionStored=\(receipt.dismissAction != nil)",
            "actionInvocations=\(receipt.dismissInvocations)",
            "didUnmount=\(receipt.didUnmount)",
        ].joined(separator: " ")
    }

    /// Never request key or main status for these offscreen fixture parents.
    private final class FixtureParentWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func mount<V: View>(_ view: V, index: Int) -> NSWindow {
        let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: 400, height: 260)
        let window = FixtureParentWindow(contentRect: frame, styleMask: [.borderless],
                                       backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func cleanup(_ window: NSWindow, receipt: Receipt) {
        guard window.contentView != nil else { return }
        // Deferred failure cleanup only. It cannot satisfy either dismissal
        // assertion because those assertions have already completed or failed.
        if let sheet = window.attachedSheet, sheet.sheetParent === window {
            window.endSheet(sheet)
        }
        closeFixture(window, receipt: receipt)
    }

    private func closeFixture(_ window: NSWindow, receipt: Receipt) {
        guard window.contentView != nil else { return }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        receipt.dismissAction = nil
    }

    private func wait(windows: [NSWindow], _ failure: String,
                      diagnostics: () -> String, until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed() && ContinuousClock.now < deadline {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
                window.attachedSheet?.displayIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        let succeeded = observed()
        if !succeeded {
            // Evaluate the independent states while the actual sheets still
            // exist, before the enclosing defer can detach anything.
            try #require(succeeded, Comment(rawValue: failure + "\n" + diagnostics()))
        }
    }
}
