/// Route one menu invocation without falling through to a different window.
@MainActor
package enum WindowPasteRouting {
    /// - Input: captured key window, live key check, exact owner lookup, and two paste handlers.
    /// - Output: true if one handler consumed the paste.
    /// - What: looks up only the captured window; a native fallback uses that same window, never another owner.
    /// - Dependencies: caller's owner registry and native responder.
    package static func perform<Window: AnyObject, Owner>(
        forKeyWindow window: Window?,
        isStillKey: (Window) -> Bool,
        owner: (Window) -> Owner?,
        pasteInOwnedChat: (Owner, Window) -> Bool,
        pasteToFirstResponder: (Window) -> Bool
    ) -> Bool {
        guard let window, isStillKey(window) else { return false }
        if let owner = owner(window), pasteInOwnedChat(owner, window) { return true }
        // A custom handler can run AppKit callbacks before declining paste.
        guard isStillKey(window) else { return false }
        return pasteToFirstResponder(window)
    }
}
