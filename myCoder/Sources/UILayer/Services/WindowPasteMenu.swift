import AppKit
import MyCoderCore

/// Custom Edit → Paste routes AppKit's captured key window, never a global chat.
@MainActor
package enum WindowPasteMenu {
    /// - Input: current key window, exact registered owner lookup and ordinary scene admission.
    /// - Output: true if an admitted chat or native responder consumed the paste.
    /// - What: refuses a mismatched workspace before either route; direct fixtures keep existing behavior.
    /// - Dependencies: ChatPasteCoordinator, WindowPasteRouting.
    @discardableResult
    package static func perform(forKeyWindow window: NSWindow?,
                                coordinatorForWindow: (NSWindow) -> ChatPasteCoordinator?,
                                admitsWindow: (NSWindow) -> Bool = { _ in true }) -> Bool {
        perform(forKeyWindow: window, coordinatorForWindow: coordinatorForWindow,
                isStillKey: { $0.isKeyWindow }, admitsWindow: admitsWindow)
    }

    /// - Input: captured window, coordinator lookup, live key check and scene admission.
    /// - Output: whether the current admitted owner or its first responder accepted the paste.
    /// - What: rechecks admission before both existing routes; native fallback never uses another window.
    /// - Dependencies: NSApplication.sendAction, WindowPasteRouting.
    static func perform(forKeyWindow window: NSWindow?,
                        coordinatorForWindow: (NSWindow) -> ChatPasteCoordinator?,
                        isStillKey: (NSWindow) -> Bool,
                        admitsWindow: (NSWindow) -> Bool = { _ in true }) -> Bool {
        WindowPasteRouting.perform(
            forKeyWindow: window,
            isStillKey: { isStillKey($0) && admitsWindow($0) },
            owner: coordinatorForWindow,
            pasteInOwnedChat: { owner, destination in
                guard isStillKey(destination), admitsWindow(destination) else { return false }
                return owner.tryOwnedMenuPaste(in: destination)
            },
            pasteToFirstResponder: { destination in
                guard isStillKey(destination), admitsWindow(destination),
                      let responder = destination.firstResponder else { return false }
                let action = #selector(NSText.paste(_:))
                guard responder.responds(to: action) else { return false }
                return NSApp?.sendAction(action, to: responder, from: nil) ?? false
            })
    }
}
