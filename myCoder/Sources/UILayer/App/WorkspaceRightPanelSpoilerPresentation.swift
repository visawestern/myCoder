import Foundation
import Observation
import SwiftUI
import MyCoderServices
import MyCoderStorage

/// The actual panel mount is independent of the scene's longer-lived layout.
@MainActor
@Observable
package final class WorkspaceRightPanelDisclosureLifetime {
    package private(set) var visitID: UUID?

    package init() {}

    /// - Input: actual panel appearance.
    /// - Output: a fresh disclosure visit unless already mounted.
    /// - What: a retained callback cannot borrow a later remount's visit.
    /// - Dependencies: the panel's observed local lifetime.
    package func appear() {
        if visitID == nil { visitID = UUID() }
    }

    /// - Input: actual panel disappearance.
    /// - Output: no presentable disclosure visit.
    /// - What: hide the pane without destroying its scene-owned layout.
    /// - Dependencies: the panel's observed local lifetime.
    package func disappear() { visitID = nil }
}

/// One mounted workspace's passive right-panel collapse choices. Only changed
/// exact display layouts are retained, and a new scene starts with app defaults.
@MainActor
@Observable
package final class WorkspaceRightPanelSpoilerPresentation {
    private struct ScopeKey: Hashable {
        let projectID: [UInt8]?
        let projectPath: [UInt8]?
        let chatID: [UInt8]?
        let chatDirectory: [UInt8]?

        init(_ scope: WorkspaceSceneSelectionScope) {
            projectID = scope.projectID.map { Array($0.utf8) }
            projectPath = scope.projectPath.map { Array($0.utf8) }
            chatID = scope.chatID.map { Array($0.utf8) }
            chatDirectory = scope.chatDirectory.map { Array($0.utf8) }
        }
    }

    private enum Key: Hashable {
        case directChat([UInt8]?)
        case sceneScope(ScopeKey)
    }

    /// Read-only snapshot of the already-existing backend; no selection setter
    /// or operation is exposed to the disclosure control.
    package struct Backend {
        package let selection: WorkspaceSceneSelectionSnapshot
        package let visit: WorkspaceSceneBackendVisit
        package let bridge: DatabaseBridge

        package init(selection: WorkspaceSceneSelectionSnapshot, visit: WorkspaceSceneBackendVisit,
                     bridge: DatabaseBridge) {
            self.selection = selection
            self.visit = visit
            self.bridge = bridge
        }
    }

    package let ownerID: UUID?
    @ObservationIgnored private var snapshots: [Key: Set<RightPanelSection>] = [:]
    private var revision = 0

    package init(ownerID: UUID? = nil) { self.ownerID = ownerID }

    /// - Input: immutable layout key.
    /// - Output: this mounted owner's collapse set.
    /// - What: untouched layouts inherit defaults without retaining entries.
    /// - Dependencies: exact key and observed revision.
    private func collapsed(for key: Key) -> Set<RightPanelSection> {
        _ = revision
        return snapshots[key] ?? RightPanelSpoilerLogic.defaultCollapsed
    }

    /// - Input: current section and exact layout key.
    /// - Output: changed collapse set in this owner only.
    /// - What: retain only changed choices until the owning scene closes.
    /// - Dependencies: RightPanelSpoilerLogic and this scene's state.
    private func toggle(_ section: RightPanelSection, for key: Key) {
        let updated = RightPanelSpoilerLogic.toggled(section, in: collapsed(for: key))
        snapshots[key] = updated == RightPanelSpoilerLogic.defaultCollapsed ? nil : updated
        revision += 1
    }

    /// - Input: immutable direct-mount chat identity.
    /// - Output: the direct mount's original collapse state.
    /// - What: retain the existing chat-only behavior for isolated callers.
    /// - Dependencies: exact chat bytes.
    package func collapsed(in chatID: String?) -> Set<RightPanelSection> {
        collapsed(for: .directChat(chatID.map { Array($0.utf8) }))
    }

    /// - Input: section and direct-mount chat.
    /// - Output: changed local disclosure state.
    /// - What: direct fixtures preserve their original chat-only behavior.
    /// - Dependencies: exact chat bytes.
    package func toggle(_ section: RightPanelSection, in chatID: String?) {
        toggle(section, for: .directChat(chatID.map { Array($0.utf8) }))
    }

    /// - Input: actual direct panel's immutable chat.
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

    /// - Input: exact mounted scene, native panel and current read-only backend snapshot.
    /// - Output: the ordinary right panel's byte-scoped presentation binding.
    /// - What: disclosure captures the originating visit; stale clicks cannot
    ///   mutate a former chat, reopen receipt or another scene's layout.
    /// - Dependencies: actual scene owner and immutable native/backend receipts.
    package func binding(scene: WorkspaceSceneSelectionPresentation?, panel: WorkspacePanelVisibilityPresentation?,
                         sceneID: UUID?, lifetime: WorkspaceRightPanelDisclosureLifetime,
                         backend: @escaping () -> Backend) -> RightPanelSpoilerBinding {
        let presented = backend()
        let key = Key.sceneScope(ScopeKey(presented.selection.scope))
        let permit = capturePermit(scene: scene, panel: panel, sceneID: sceneID,
                                   lifetime: lifetime, presented: presented, backend: backend)
        return RightPanelSpoilerBinding(collapsed: collapsed(for: key), onToggle: { section in
            guard permit() else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                self.toggle(section, for: key)
            }
        })
    }

    /// - Input: the current scene, native attachment and backend identity at presentation.
    /// - Output: a recheck for only that exact mounted visit.
    /// - What: no current owner or scope may be borrowed by a retained callback;
    ///   project/chat ABA, hide/reopen, bridge replacement and foreign owners deny.
    /// - Dependencies: observation-backed scene and native presentation receipts.
    private func capturePermit(scene: WorkspaceSceneSelectionPresentation?, panel: WorkspacePanelVisibilityPresentation?,
                               sceneID: UUID?, lifetime: WorkspaceRightPanelDisclosureLifetime, presented: Backend,
                               backend: @escaping () -> Backend) -> () -> Bool {
        guard let ownerID, sceneID == ownerID, let scene, scene.ownerID == ownerID,
              let panel, panel.ownerID == ownerID, let nativeID = panel.livePresentationID,
              let mountID = lifetime.visitID,
              WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
                  panel: panel, backend: presented.selection, bridge: presented.bridge) else { return { false } }
        let primary = panel.isPrimaryBacked
        let local = scene.selection
        let generation = presented.bridge.db.startupReadReceipt
        if !primary && local == nil { return { false } }
        return {
            let current = backend()
            guard lifetime.visitID == mountID, current.bridge === presented.bridge, current.visit == presented.visit,
                  current.selection.scope == presented.selection.scope,
                  current.bridge.db.startupReadReceipt == generation,
                  panel.isPrimaryBacked == primary, panel.livePresentationID == nativeID,
                  scene.selection?.visitID == local?.visitID,
                  WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
                      panel: panel, backend: current.selection, bridge: current.bridge) else { return false }
            if primary { return true }
            guard let local else { return false }
            return scene.isCurrent(local, sceneID: sceneID, bridge: current.bridge)
        }
    }
}
