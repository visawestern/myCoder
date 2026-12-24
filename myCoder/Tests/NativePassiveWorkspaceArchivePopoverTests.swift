import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderUI

/// Native rendering of synthetic content through the shared archive anchor.
@MainActor
@Suite("Passive archive popover", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"))
struct NativePassiveWorkspaceArchivePopoverTests {
    private enum Branch: Hashable { case wide, compact, popup }

    @MainActor private final class Receipt {
        var owner: WorkspaceSidebarPresentation?
        var buttons: [Branch: PrimitiveButtonStyleConfiguration] = [:]
        weak var wide: NSView?
        weak var compact: NSView?
        weak var popup: NSView?
        var dismiss: DismissAction?
        var presentedAtAppearance: Bool?

        func record(_ view: NSView, _ branch: Branch) {
            switch branch {
            case .wide: wide = view
            case .compact: compact = view
            case .popup: popup = view
            }
        }
    }

    @MainActor private struct Marker: NSViewRepresentable {
        let receipt: Receipt
        let branch: Branch

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            receipt.record(view, branch)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            receipt.record(view, branch)
        }
    }

    @MainActor private struct CaptureStyle: PrimitiveButtonStyle {
        let receipt: Receipt
        let branch: Branch

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { receipt.buttons[branch] = configuration }
        }
    }

    @MainActor private struct PopupProbe: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.isPresented) private var isPresented
        let receipt: Receipt

        var body: some View {
            Text(verbatim: "Fictional archive content")
                .frame(width: 160, height: 70)
                .background(Marker(receipt: receipt, branch: .popup))
                .onAppear {
                    receipt.dismiss = dismiss
                    receipt.presentedAtAppearance = isPresented
                }
        }
    }

    @MainActor private struct Sample: View {
        @Environment(WorkspaceSidebarPresentation.self) private var presentation
        let width: CGFloat
        let receipt: Receipt

        var body: some View {
            @Bindable var scoped = presentation
            WorkspaceArchivePopoverPresenter(
                isPresented: $scoped.showArchivePopover,
                full: { button(.wide, width: 260, binding: $scoped.showArchivePopover) },
                compact: { button(.compact, width: 32, binding: $scoped.showArchivePopover) },
                popup: { PopupProbe(receipt: receipt) }
            )
            .frame(width: width)
            .onAppear { receipt.owner = presentation }
        }

        private func button(_ branch: Branch, width: CGFloat, binding: Binding<Bool>) -> some View {
            WorkspaceArchivePopoverControls.trigger(isPresented: binding) {
                Color.clear.frame(width: width, height: 24)
                    .background(Marker(receipt: receipt, branch: branch))
            }
            .buttonStyle(CaptureStyle(receipt: receipt, branch: branch))
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor private final class NativeIdentity {
        private weak var original: NSWindow?
        init(_ window: NSWindow) { original = window }
        var goneOrHidden: Bool { original?.isVisible != true }
    }

    @Test("Both widths present distinct native popup content with independent bindings")
    func opensAndDismissesSequentially() async throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let a = Receipt(), b = Receipt()
        let first = mount(Sample(width: 400, receipt: a).modifier(WorkspaceSidebarSceneScope()),
                          width: 400, index: 0)
        let second = mount(Sample(width: 72, receipt: b).modifier(WorkspaceSidebarSceneScope()),
                           width: 72, index: 1)
        defer {
            cleanup(first, receipt: a)
            cleanup(second, receipt: b)
        }
        try await wait([first, second], receipts: [a, b], "Both actual variant markers and actions") {
            a.owner != nil && b.owner != nil && a.buttons[.wide] != nil && b.buttons[.compact] != nil
                && visible(a.wide, in: first) && !visible(a.compact, in: first)
                && visible(b.compact, in: second) && !visible(b.wide, in: second)
        }
        let aOwner = try #require(a.owner)
        let bOwner = try #require(b.owner)
        try #require(aOwner !== bOwner)
        try #require(!aOwner.showArchivePopover && !bOwner.showArchivePopover)

        try await exercise(.wide, receipt: a, parent: first, other: b, otherParent: second)
        try await exercise(.compact, receipt: b, parent: second, other: a, otherParent: first)
        #expect(!aOwner.showArchivePopover && !bOwner.showArchivePopover)
    }

    private func exercise(_ branch: Branch, receipt: Receipt, parent: NSWindow,
                          other: Receipt, otherParent: NSWindow) async throws {
        let action = try #require(receipt.buttons[branch])
        let owner = try #require(receipt.owner)
        let otherOwner = try #require(other.owner)
        try #require(!owner.showArchivePopover && !otherOwner.showArchivePopover)
        action.trigger()
        try await wait([parent, otherParent], receipts: [receipt, other], "Actual native archive popup") {
            owner.showArchivePopover && !otherOwner.showArchivePopover
                && receipt.dismiss != nil && popupVisible(receipt, parent: parent, otherParent: otherParent)
                && !popupVisible(other, parent: otherParent, otherParent: parent)
        }
        let identity = try capturePopup(receipt, parent: parent, otherParent: otherParent)
        let dismiss = try #require(receipt.dismiss)
        receipt.dismiss = nil
        dismiss()
        try await wait([parent, otherParent], receipts: [receipt, other], "DismissAction clears only its bound native popup") {
            !owner.showArchivePopover && !otherOwner.showArchivePopover && identity.goneOrHidden
                && !popupVisible(receipt, parent: parent, otherParent: otherParent)
        }
    }

    private func capturePopup(_ receipt: Receipt, parent: NSWindow, otherParent: NSWindow) throws -> NativeIdentity {
        try #require(popupVisible(receipt, parent: parent, otherParent: otherParent))
        let window = try #require(receipt.popup?.window)
        // SwiftUI does not promise to expose this window as an AppKit child.
        let attached = window.parent === parent || parent.childWindows?.contains(where: { $0 === window }) == true
        print("A01_ARCHIVE_POPUP native=1 parentMatch=\(attached) envPresented=\(String(describing: receipt.presentedAtAppearance))")
        return NativeIdentity(window)
    }

    private func popupVisible(_ receipt: Receipt, parent: NSWindow, otherParent: NSWindow) -> Bool {
        guard let window = receipt.popup?.window, window !== parent, window !== otherParent else { return false }
        return visible(receipt.popup, in: window)
    }

    private func visible(_ view: NSView?, in window: NSWindow) -> Bool {
        guard window.isVisible, let view, view.window === window,
              let root = window.contentView, view.isDescendant(of: root), !view.isHiddenOrHasHiddenAncestor else { return false }
        let rect = view.visibleRect
        return rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }

    private func mount<V: View>(_ view: V, width: CGFloat, index: Int) -> NSWindow {
        let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: width, height: 160)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func cleanup(_ window: NSWindow, receipt: Receipt) {
        receipt.owner?.showArchivePopover = false
        receipt.dismiss = nil
        receipt.buttons.removeAll()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], receipts: [Receipt], _ failure: String,
                      until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed() && ContinuousClock.now < deadline {
            for window in windows + receipts.compactMap({ $0.popup?.window }) {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(observed(), Comment(rawValue: failure))
    }
}
