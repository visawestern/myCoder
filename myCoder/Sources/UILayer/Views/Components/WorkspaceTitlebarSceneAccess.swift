import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Byte-exact identity of one already presented titlebar tab. No active
/// destination is constructed here and no tab operation is performed.
package struct WorkspaceTitlebarTabIdentity: Equatable {
    package let id: String
    package let directory: String
    package let title: String
    package let pinned: Bool

    /// - Input: the existing displayed tab's exact fields.
    /// - Output: immutable tab identity for an admission receipt.
    /// - What: preserves original bytes without selecting a destination.
    /// - Dependencies: stored String fields.
    package init(id: String, directory: String, title: String, pinned: Bool) {
        self.id = id
        self.directory = directory
        self.title = title
        self.pinned = pinned
    }

    /// - Input: two tab identities.
    /// - Output: exact order-key equality including displayed title and pin state.
    /// - What: byte-distinct identifiers and changed menu labels cannot alias.
    /// - Dependencies: UTF-8 bytes.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.directory.utf8.elementsEqual(rhs.directory.utf8)
            && lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.pinned == rhs.pinned
    }
}

/// A presentation-only receipt for the old primary titlebar. Shared backend
/// identity alone cannot authorize a retained tab menu or dialog.
package enum WorkspaceTitlebarAdmission {
    package struct Stamp: Equatable {
        let stateOwner: ObjectIdentifier
        let bridge: ObjectIdentifier
        let scope: WorkspaceSceneSelectionScope
        let backendVisit: WorkspaceSceneBackendVisit
        let sceneID: UUID?
        let holder: ObjectIdentifier?
        let panel: ObjectIdentifier?
        let nativeID: UUID?
        let localVisit: UUID?
    }

    package struct Receipt: Equatable {
        let nonce: UUID
        let stamp: Stamp
        let tabs: [WorkspaceTitlebarTabIdentity]
        let target: WorkspaceTitlebarTabIdentity?
    }

    /// - Input: exact ordinary scene and its current backend.
    /// - Output: whether the old shared titlebar can be presented.
    /// - What: a genuinely direct mount stays unchanged; secondary visual selections
    ///   never show or operate the process-owned tab strip.
    /// - Dependencies: primary role and live scene admission.
    @MainActor
    package static func canPresent(scene: WorkspaceSceneSelectionPresentation?, sceneID: UUID?,
                                   panel: WorkspacePanelVisibilityPresentation?,
                                   backend: WorkspaceSceneSelectionSnapshot, bridge: DatabaseBridge) -> Bool {
        if scene == nil, sceneID == nil, panel == nil { return true }
        guard panel?.isPrimaryBacked == true else { return false }
        return WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
            panel: panel, backend: backend, bridge: bridge)
    }

    /// - Input: current existing scene, backend visit and actual native presentation.
    /// - Output: an immutable admission stamp, or nil on a wrong/hidden owner.
    /// - What: native close/hide/reopen and a backend A→B→A invalidate old callbacks.
    /// - Dependencies: exact owner, bridge, scope and backend ownership epochs.
    @MainActor
    package static func stamp(stateOwner: AnyObject, scene: WorkspaceSceneSelectionPresentation?,
                              sceneID: UUID?, panel: WorkspacePanelVisibilityPresentation?,
                              backend: WorkspaceSceneSelectionSnapshot, backendVisit: WorkspaceSceneBackendVisit,
                              bridge: DatabaseBridge) -> Stamp? {
        guard canPresent(scene: scene, sceneID: sceneID, panel: panel, backend: backend, bridge: bridge)
        else { return nil }
        return .init(stateOwner: ObjectIdentifier(stateOwner), bridge: ObjectIdentifier(bridge),
            scope: backend.scope, backendVisit: backendVisit, sceneID: sceneID,
            holder: scene.map { ObjectIdentifier($0) }, panel: panel.map { ObjectIdentifier($0) },
            nativeID: panel?.livePresentationID, localVisit: scene?.selection?.visitID)
    }

    /// - Input: present ownership stamp, exact tab list and optional offered row.
    /// - Output: one immutable receipt or no admission.
    /// - What: a Swift-equivalent alias must not enter the original String-ID tab operations.
    /// - Dependencies: exact ordered identity and existing canonical tab uniqueness.
    package static func capture(stamp: Stamp?, tabs: [WorkspaceTitlebarTabIdentity],
                                target: WorkspaceTitlebarTabIdentity? = nil) -> Receipt? {
        guard let stamp, Set(tabs.map(\.id)).count == tabs.count,
              target.map({ tabs.contains($0) }) != false else { return nil }
        return .init(nonce: UUID(), stamp: stamp, tabs: tabs, target: target)
    }

    /// - Input: original view/menu/dialog receipt and the current exact owner/tab list.
    /// - Output: true only while the same operation still identifies the same presentation.
    /// - What: stale or changed bulk-tab scope cannot authorize an existing callback.
    /// - Dependencies: exact stamp and ordered tab identities.
    package static func isCurrent(_ receipt: Receipt?, stamp: Stamp?,
                                  tabs: [WorkspaceTitlebarTabIdentity]) -> Bool {
        guard let receipt, let stamp, receipt.stamp == stamp, receipt.tabs == tabs else { return false }
        return receipt.target.map { tabs.contains($0) } != false
    }
}

/// All ordinary titlebar controls resolve the same live presentation. This
/// adapter never changes AppState selection or publishes another destination.
@MainActor
struct WorkspaceTitlebarSceneAccess: DynamicProperty {
    @EnvironmentObject private var appState: AppState
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel: WorkspacePanelVisibilityPresentation?
    @Environment(WorkspaceSceneSelectionPresentation.self) private var scene: WorkspaceSceneSelectionPresentation?
    @Environment(\.passiveTextPoolOwnerID) private var sceneID

    var canPresent: Bool {
        WorkspaceTitlebarAdmission.canPresent(scene: scene, sceneID: sceneID, panel: panel,
            backend: appState.workspaceSceneBackendSelection, bridge: appState.databaseBridge)
    }

    private var stamp: WorkspaceTitlebarAdmission.Stamp? {
        WorkspaceTitlebarAdmission.stamp(stateOwner: appState, scene: scene, sceneID: sceneID, panel: panel,
            backend: appState.workspaceSceneBackendSelection, backendVisit: appState.workspaceSceneBackendVisit,
            bridge: appState.databaseBridge)
    }

    private var tabIdentities: [WorkspaceTitlebarTabIdentity] {
        appState.openChatTabs.map(Self.identity)
    }

    /// - Input: the displayed existing tab, or nil for a strip-wide action.
    /// - Output: exact receipt captured by that displayed control.
    /// - What: the delayed menu may never substitute a newer tab list.
    /// - Dependencies: WorkspaceTitlebarAdmission.
    func capture(target: ChatTab? = nil) -> WorkspaceTitlebarAdmission.Receipt? {
        WorkspaceTitlebarAdmission.capture(stamp: stamp, tabs: tabIdentities, target: target.map(Self.identity))
    }

    /// - Input: the receipt originally displayed by the control.
    /// - Output: whether that exact current origin still permits the existing callback.
    /// - What: deny stale native, selection, tab and backend ownership without routing anything.
    /// - Dependencies: WorkspaceTitlebarAdmission.
    func isCurrent(_ receipt: WorkspaceTitlebarAdmission.Receipt?) -> Bool {
        WorkspaceTitlebarAdmission.isCurrent(receipt, stamp: stamp, tabs: tabIdentities)
    }

    /// - Input: one existing process titlebar tab.
    /// - Output: immutable admission identity.
    /// - What: read only the already presented metadata.
    /// - Dependencies: ChatTab.
    private static func identity(_ tab: ChatTab) -> WorkspaceTitlebarTabIdentity {
        .init(id: tab.id, directory: tab.directory, title: tab.title, pinned: tab.isPinned)
    }
}
