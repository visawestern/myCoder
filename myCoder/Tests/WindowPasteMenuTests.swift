import AppKit
import Testing
@testable import MyCoderUI

/// Uses only uniquely named fixture pasteboards. The native text view records
/// the explicit AppKit action without invoking real paste or its superclass.
@MainActor
@Suite("Exact-window menu Paste", .serialized)
struct WindowPasteMenuTests {
    private final class TextActionRecorder: NSTextView {
        private(set) var invocations = 0
        override func paste(_ sender: Any?) { invocations += 1 }
    }

    @Test func ownedComposersAndUnregisteredSheetDoNotSharePaste() throws {
        _ = NSApplication.shared
        let a = makeWindow()
        let b = makeWindow()
        let sheet = makeWindow()
        defer {
            a.close()
            b.close()
            sheet.close()
        }

        let boardA = NSPasteboard.withUniqueName()
        let boardB = NSPasteboard.withUniqueName()
        defer {
            boardA.releaseGlobally()
            boardB.releaseGlobally()
        }
        boardA.clearContents()
        boardB.clearContents()
        try #require(boardA.setString("synthetic first chat", forType: .string))
        try #require(boardB.setString("synthetic second chat", forType: .string))

        var first: [String] = []
        var second: [String] = []
        let pasteA = coordinator(for: a, board: boardA) { first.append($0) }
        let pasteB = coordinator(for: b, board: boardB) { second.append($0) }

        let owner: (NSWindow) -> ChatPasteCoordinator? = {
            $0 === a ? pasteA : $0 === b ? pasteB : nil
        }
        var key: NSWindow? = b
        let isCurrent: (NSWindow) -> Bool = { $0 === key }
        func paste(_ window: NSWindow?) -> Bool {
            WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: owner, isStillKey: isCurrent)
        }

        #expect(paste(b))
        #expect(!paste(a))
        #expect(first.isEmpty)
        #expect(second == ["synthetic second chat"])
        key = a
        #expect(paste(a))
        #expect(first == ["synthetic first chat"])
        #expect(second == ["synthetic second chat"])

        let sheetEditor = TextActionRecorder(frame: sheet.contentLayoutRect)
        sheet.contentView = sheetEditor
        try #require(sheet.makeFirstResponder(sheetEditor))
        key = sheet
        #expect(paste(sheet))
        #expect(sheetEditor.invocations == 1)
        #expect(first == ["synthetic first chat"])
        #expect(second == ["synthetic second chat"])

        let searchEditor = TextActionRecorder(frame: a.contentLayoutRect)
        a.contentView = searchEditor
        try #require(a.makeFirstResponder(searchEditor))
        key = a
        #expect(paste(a))
        #expect(searchEditor.invocations == 1)
        #expect(first == ["synthetic first chat"])
        #expect(second == ["synthetic second chat"])
        #expect(sheetEditor.invocations == 1)
    }

    /// - Input: fixture window, unique pasteboard, and its text recorder.
    /// - Output: composer coordinator that cannot read the general pasteboard in this fixture.
    /// - What: uses synthetic text and suppresses the normal attachment import.
    /// - Dependencies: ChatPasteCoordinator, MessageAttachmentStore.
    private func coordinator(for window: NSWindow, board: NSPasteboard,
                             insert: @escaping (String) -> Void) -> ChatPasteCoordinator {
        let coordinator = ChatPasteCoordinator(pasteboardProvider: { board },
                                               importHandler: { _ in false },
                                               keyWindowCheck: { $0 === window })
        coordinator.register(store: MessageAttachmentStore(), onInsertText: insert)
        return coordinator
    }

    /// - Input: none.
    /// - Output: a native fixture window that is not shown or made frontmost.
    /// - What: supplies an independent responder chain.
    /// - Dependencies: NSWindow.
    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}
