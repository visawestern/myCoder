import Foundation
import Observation
import SwiftUI
import MyCoderServices

/// One mounted workspace's passive right-panel collapse choices. Only changed
/// chat layouts are retained, and a new scene starts with app defaults.
@MainActor
@Observable
package final class WorkspaceRightPanelSpoilerPresentation {
    private struct ChatKey: Hashable {
        let bytes: [UInt8]?
        init(_ chatID: String?) { bytes = chatID.map { Array($0.utf8) } }
    }

    @ObservationIgnored private var snapshots: [ChatKey: Set<RightPanelSection>] = [:]
    private var revision = 0

    package init() {}

    /// - Input: immutable chat identity.
    /// - Output: current mounted scene's collapse set.
    /// - What: untouched chats inherit app defaults without retaining entries.
    /// - Dependencies: scene-local exact chat key and observed revision.
    package func collapsed(in chatID: String?) -> Set<RightPanelSection> {
        _ = revision
        return snapshots[ChatKey(chatID)] ?? RightPanelSpoilerLogic.defaultCollapsed
    }

    /// - Input: current panel chat and section.
    /// - Output: changed collapse set in this owner only.
    /// - What: retain changed chat choices until the owning scene closes.
    /// - Dependencies: RightPanelSpoilerLogic and this scene's state.
    package func toggle(_ section: RightPanelSection, in chatID: String?) {
        let updated = RightPanelSpoilerLogic.toggled(section, in: collapsed(in: chatID))
        let key = ChatKey(chatID)
        snapshots[key] = updated == RightPanelSpoilerLogic.defaultCollapsed ? nil : updated
        revision += 1
    }

    /// - Input: actual panel's immutable chat.
    /// - Output: the presentation binding consumed by its section views.
    /// - What: capture the exact chat, not live selection in a later callback.
    /// - Dependencies: RightPanelSpoilerBinding and this scene's state.
    package func binding(chatID: String?) -> RightPanelSpoilerBinding {
        RightPanelSpoilerBinding(collapsed: collapsed(in: chatID), onToggle: { section in
            withAnimation(.easeOut(duration: 0.15)) {
                self.toggle(section, in: chatID)
            }
        })
    }
}
