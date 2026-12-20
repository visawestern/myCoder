import Foundation

/// One visible chat in one ContentView. Sharing an AppState or a database
/// does not make its windows interchangeable export destinations.
package struct ChatExportScope: Equatable, Sendable {
    private let windowID: UUID
    package let sessionID: String

    /// - Input: the originating window token and the selected or visible chat.
    /// - Output: an export scope only when both are present.
    /// - What: never uses an app-wide fallback for an unmounted panel.
    /// - Dependencies: none.
    package init?(windowID: UUID?, sessionID: String?) {
        guard let windowID, let sessionID, !sessionID.isEmpty else { return nil }
        self.windowID = windowID
        self.sessionID = sessionID
    }

    /// - Input: the menu variant chosen for this chat.
    /// - Output: a notification carrying the variant and exact scope.
    /// - What: targets one visible chat instead of broadcasting an export request.
    /// - Dependencies: `Notification.Name.exportChat`.
    package func request(_ variant: ChatExportVariant) -> Notification {
        Notification(name: .exportChat, userInfo: ["scope": self, "variant": variant])
    }

    /// - Input: a notification received by this chat panel.
    /// - Output: the requested format, or nil for foreign and unscoped events.
    /// - What: refuses to export another window or a chat selected later.
    /// - Dependencies: `matches`.
    package func variant(for note: Notification) -> ChatExportVariant? {
        guard note.name == .exportChat, matches(note) else { return nil }
        return note.userInfo?["variant"] as? ChatExportVariant
    }

    /// - Input: a notification for an export or its completion.
    /// - Output: true only for this window and chat.
    /// - What: equality requires the full typed origin, not a shared database or chat ID alone.
    /// - Dependencies: `ChatExportScope`.
    package func matches(_ note: Notification) -> Bool {
        (note.userInfo?["scope"] as? Self) == self
    }

    /// - Input: whether export produced content and, for Copy, reached the pasteboard.
    /// - Output: completion notification visible only to the originating chat.
    /// - What: does not animate another top bar or clear its copy indicator.
    /// - Dependencies: `Notification.Name.copyEntireChatCompleted`, `copyEntireChatUnavailable`.
    package func copyOutcome(succeeded: Bool) -> Notification {
        Notification(name: succeeded ? .copyEntireChatCompleted : .copyEntireChatUnavailable,
                     userInfo: ["scope": self])
    }
}
