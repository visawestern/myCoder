import Foundation

/// Selection state of the floating navigator, not of the chat itself.
package struct UserMessageNavigatorPaging {
    package private(set) var cursorID: String?

    package init() {}

    /// - Input: the ordered index and the message currently in view.
    /// - Output: the selected index, or the chat's current index when following.
    /// - What: ignores a cursor that no longer exists in the index.
    /// - Dependencies: `UserMessageIndexEntry`.
    package func effectiveIndex(entries: [UserMessageIndexEntry], currentID: String?) -> Int? {
        if let cursorID, let index = index(of: cursorID, entries: entries) { return index }
        guard let currentID else { return nil }
        return index(of: currentID, entries: entries)
    }

    /// - Input: exact saved message ID and ordered navigator entries.
    /// - Output: the matching position, or nil for a missing ID.
    /// - What: opening and live follow normally target the tail. Resolve it
    ///   without scanning the whole index, with the same identity as a step.
    /// - Dependencies: saved IDs are unique and compared by UTF-8 bytes.
    private func index(of id: String, entries: [UserMessageIndexEntry]) -> Int? {
        if entries.last?.id.utf8.elementsEqual(id.utf8) == true { return entries.count - 1 }
        return entries.firstIndex { $0.id.utf8.elementsEqual(id.utf8) }
    }

    /// - Input: the ordered index and currently visible message.
    /// - Output: the bounded visible range of navigator entries.
    /// - What: keeps the cursor's dot in the rendered window.
    /// - Dependencies: `UserMessageNavigatorLogic.windowRange`.
    package func window(entries: [UserMessageIndexEntry], currentID: String?) -> Range<Int> {
        UserMessageNavigatorLogic.windowRange(
            currentIndex: effectiveIndex(entries: entries, currentID: currentID) ?? 0,
            total: entries.count
        )
    }

    /// - Input: direction, ordered index and currently visible message.
    /// - Output: the dot to center in the navigator, not a chat jump.
    /// - What: moves an existing position without wrapping; absent one, enters at the respective edge.
    /// - Dependencies: `UserMessageNavigatorLogic.steppedIndex`.
    package mutating func step(
        _ direction: UserMessageNavigatorLogic.NavigatorDirection,
        entries: [UserMessageIndexEntry], currentID: String?
    ) -> String? {
        guard !entries.isEmpty else { return nil }
        let target: Int?
        if let position = effectiveIndex(entries: entries, currentID: currentID) {
            target = UserMessageNavigatorLogic.steppedIndex(
                from: position, direction: direction, messageCount: entries.count
            )
        } else {
            target = direction == .up ? entries.count - 1 : 0
        }
        guard let target, entries.indices.contains(target) else { return nil }
        let id = entries[target].id
        cursorID = id
        return id
    }

    /// The chat-jump receipt is deliberately not returned from `step`.
    package struct DotSelection {
        fileprivate let id: String

        /// - Input: the chat's selection handler.
        /// - Output: none.
        /// - What: invokes the handler only for this dot, after state writeback.
        /// - Dependencies: none.
        package func dispatch(to onSelect: (String) -> Void) {
            onSelect(id)
        }
    }

    /// - Input: the clicked dot.
    /// - Output: an explicit jump to that message, separate from any mutation.
    /// - What: updates the cursor before the caller dispatches the jump.
    /// - Dependencies: none.
    package mutating func select(_ id: String) -> DotSelection {
        cursorID = id
        return DotSelection(id: id)
    }

    /// - Input: the message now visible in the chat.
    /// - Output: none.
    /// - What: a matching chat jump keeps the cursor; manual movement resumes following.
    /// - Dependencies: none.
    package mutating func follow(_ currentID: String?) {
        guard let cursorID else { return }
        if currentID?.utf8.elementsEqual(cursorID.utf8) != true {
            self.cursorID = nil
        }
    }
}

/// Shared hit dimensions for the actual navigator frame and buttons.
package enum UserMessageNavigatorMetrics {
    package static let dotSize: CGFloat = 18
    package static let stepSize = CGSize(width: 30, height: 24)
    package static let stepFontSize: CGFloat = 12
    package static let stepGap: CGFloat = 10
    package static let width: CGFloat = 36
}
