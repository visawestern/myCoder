import AppKit
import SwiftUI
import Testing
@testable import MyCoderUI

@MainActor
@Suite("Mounted chat paste registration", .serialized)
struct ChatPanelPasteRegistrationTests {
    @MainActor
    private struct Composer: View {
        let isMounted: Bool
        let coordinator: ChatPasteCoordinator
        let store: MessageAttachmentStore
        let insert: (String) -> Void
        let left: () -> Void

        var body: some View {
            Group {
                if isMounted {
                    Color.clear
                        .modifier(ChatPanelPasteRegistration(coordinator: coordinator, store: store, insertText: insert))
                        .onDisappear(perform: left)
                } else {
                    Color.clear
                }
            }
            .frame(width: 120, height: 80)
        }
    }

    @Test("Late disappearance releases only the departing store and leaves no stale receiver")
    func removesOnlyTheDepartingComposer() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("synthetic chat paste", forType: .string))
        let noTextResponder = NSResponder()
        let coordinator = ChatPasteCoordinator(pasteboardProvider: { board },
                                               importHandler: { _ in false },
                                               keyWindowCheck: { _ in true },
                                               firstResponderProvider: { noTextResponder })
        let firstStore = MessageAttachmentStore()
        let secondStore = MessageAttachmentStore()
        var first: [String] = []
        var second: [String] = []
        var leftFirst = false
        var leftSecond = false
        func viewForFirst(_ shown: Bool) -> Composer {
            Composer(isMounted: shown, coordinator: coordinator, store: firstStore,
                     insert: { first.append($0) }, left: { leftFirst = true })
        }
        func viewForSecond(_ shown: Bool) -> Composer {
            Composer(isMounted: shown, coordinator: coordinator, store: secondStore,
                     insert: { second.append($0) }, left: { leftSecond = true })
        }

        let a = host(viewForFirst(true), x: -18000)
        defer { a.window.close() }
        try await waitUntil(in: a.window) {
            _ = coordinator.tryOwnedMenuPaste(in: a.window)
            return first.last == "synthetic chat paste"
        }
        let b = host(viewForSecond(true), x: -19000)
        defer { b.window.close() }
        try await waitUntil(in: b.window) {
            _ = coordinator.tryOwnedMenuPaste(in: b.window)
            return second.last == "synthetic chat paste"
        }
        let firstCount = first.count
        let secondCount = second.count
        a.view.rootView = viewForFirst(false)
        try await waitUntil(in: a.window) { leftFirst }
        #expect(coordinator.tryOwnedMenuPaste(in: b.window))
        #expect(first.count == firstCount)
        #expect(second.count == secondCount + 1)

        b.view.rootView = viewForSecond(false)
        try await waitUntil(in: b.window) { leftSecond }
        #expect(!coordinator.tryOwnedMenuPaste(in: b.window))
        #expect(first.count == firstCount)
        #expect(second.count == secondCount + 1)
    }

    private func host(_ content: Composer, x: CGFloat) -> (window: NSWindow, view: NSHostingView<Composer>) {
        let bounds = NSRect(x: x, y: -19000, width: 120, height: 80)
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    private func waitUntil(in window: NSWindow, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(condition())
    }
}
