import AppKit
import SwiftUI
import MyCoderCore

/// The scene publishes its own selection, while the exact AppKit registration
/// remains authoritative at dispatch. Neither uses the primary window as a fallback.
@MainActor
package struct AppWindowUndoCommands: Commands {
    @FocusedObject private var focusedOwner: AppState?
    private let router: AppWindowCommandRouter

    /// - Input: process registry for ordinary workspace window registrations.
    /// - Output: a command menu observing the focused workspace, not the primary owner.
    /// - What: resolves the same window for the enabled state and the eventual action.
    /// - Dependencies: AppWindowCommandRouter.
    package init(registry: AppWindowRegistry) {
        router = AppWindowCommandRouter(registry: registry)
    }

    package var body: some Commands {
        CommandMenu(L.t(AppLocalizationKey.locActions)) {
            Button(L.t(AppLocalizationKey.locUndoLastFileChange)) {
                let keyWindow = NSApp?.keyWindow
                guard router.canUndo(focusedOwner: focusedOwner, forKeyWindow: keyWindow) else { return }
                router.perform(.undoLastFileChange, forKeyWindow: keyWindow)
            }
            .keyboardShortcut("z", modifiers: [.command, .option])
            .disabled(!router.canUndo(focusedOwner: focusedOwner, forKeyWindow: NSApp?.keyWindow))
        }
    }
}
