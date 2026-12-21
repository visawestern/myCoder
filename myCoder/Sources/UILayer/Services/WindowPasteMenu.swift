import AppKit
import MyCoderCore

/// Custom Edit → Paste routes AppKit's captured key window, never a global chat.
@MainActor
package enum WindowPasteMenu {
    /// - Input: current key window and exact registered owner lookup.
    /// - Output: true if a chat paste or the window's native text paste succeeded.
    /// - What: keeps chat attachments window-local and preserves native paste in a sheet or settings field.
    /// - Dependencies: ChatPasteCoordinator, WindowPasteRouting.
    @discardableResult
    package static func perform(forKeyWindow window: NSWindow?,
                                coordinatorForWindow: (NSWindow) -> ChatPasteCoordinator?) -> Bool {
        perform(forKeyWindow: window, coordinatorForWindow: coordinatorForWindow, isStillKey: { $0.isKeyWindow })
    }

    /// - Input: the captured window, coordinator lookup and a live key-window check.
    /// - Output: whether the owner or its first responder accepted the paste.
    /// - What: scopes the native target explicitly; nil-target AppKit routing could fall back to the main window.
    /// - Dependencies: NSApplication.sendAction, WindowPasteRouting.
    static func perform(forKeyWindow window: NSWindow?,
                        coordinatorForWindow: (NSWindow) -> ChatPasteCoordinator?,
                        isStillKey: (NSWindow) -> Bool) -> Bool {
        WindowPasteRouting.perform(
            forKeyWindow: window,
            isStillKey: isStillKey,
            owner: coordinatorForWindow,
            pasteInOwnedChat: { $0.tryOwnedMenuPaste(in: $1) },
            pasteToFirstResponder: { destination in
                guard let responder = destination.firstResponder else { return false }
                let action = #selector(NSText.paste(_:))
                guard responder.responds(to: action) else { return false }
                return NSApp?.sendAction(action, to: responder, from: nil) ?? false
            })
    }
}
