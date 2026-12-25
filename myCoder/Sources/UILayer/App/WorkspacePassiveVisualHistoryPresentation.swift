import Foundation
import Observation
import MyCoderServices
import MyCoderStorage

/// Read-only visual history ownership for one mounted workspace scene.
/// This owner never changes AppState selection, active message stores, or
/// action destinations. A direct mount without an explicit bridge has no
/// visual history source and cannot fall back to the shared database.
@MainActor
@Observable
package final class WorkspacePassiveVisualHistoryPresentation {
    /// One selected visual scope, independent of active backend selection.
    /// The extra identity rejects even an exact A→B→A scope round trip.
    package struct Selection: Equatable, Sendable {
        package let selectionID: UUID
        package let scope: PassiveVisualHistoryScope
        package let databaseGeneration: DatabaseStartupReadReceipt
    }

    package let ownerID: UUID
    private let boundBridge: DatabaseBridge?
    private let visualSource: PassiveVisualHistorySource?
    package private(set) var selection: Selection?

    /// - Input: mounted passive scene UUID and its explicit database bridge.
    /// - Output: independent scene owner without a global database fallback.
    /// - What: constructs one immutable visual source per scene when a bridge exists.
    /// - Dependencies: PassiveVisualHistorySource.
    package init(ownerID: UUID, bridge: DatabaseBridge?) {
        self.ownerID = ownerID
        boundBridge = bridge
        visualSource = bridge.map { PassiveVisualHistorySource(sceneID: ownerID, bridge: $0) }
    }

    /// - Input: exact currently mounted scene and owning bridge identity.
    /// - Output: that scene's existing read-only source, or nil.
    /// - What: a missing/foreign scene or bridge never acquires this source.
    /// - Dependencies: immutable scene UUID and DatabaseBridge identity.
    package func source(sceneID: UUID?, bridge: DatabaseBridge) -> PassiveVisualHistorySource? {
        guard sceneID == ownerID, let boundBridge, boundBridge === bridge else { return nil }
        return visualSource
    }

    /// - Input: one requested passive scope and the exact current scene/bridge.
    /// - Output: current local selection receipt; identical requests keep their identity.
    /// - What: changing visual scope rotates only this scene's selection token,
    ///   never the shared backend selection. No rows are read or published here.
    /// - Dependencies: PassiveVisualHistoryScope, prepared DatabaseStartupReadReceipt.
    @discardableResult
    package func select(scope: PassiveVisualHistoryScope, sceneID: UUID?,
                        bridge: DatabaseBridge) -> Selection? {
        guard scope.owner.windowID == ownerID, source(sceneID: sceneID, bridge: bridge) != nil,
              let generation = bridge.db.startupReadReceipt else { return nil }
        if let selection, selection.scope == scope, selection.databaseGeneration == generation {
            return selection
        }
        let selected = Selection(selectionID: UUID(), scope: scope, databaseGeneration: generation)
        selection = selected
        return selected
    }

    /// - Input: captured local visual selection and the live scene/bridge.
    /// - Output: true only if this same selection and prepared generation still own delivery.
    /// - What: rejects stale scene/chat/project/visit/source revisions and A→B→A.
    /// - Dependencies: exact scope equality, immutable selection identity.
    package func isCurrent(_ selected: Selection, sceneID: UUID?, bridge: DatabaseBridge) -> Bool {
        source(sceneID: sceneID, bridge: bridge) != nil
            && selected.scope.owner.windowID == ownerID
            && selection == selected && bridge.db.startupReadReceipt == selected.databaseGeneration
    }

    /// - Input: exact scene and bridge clearing its passive display selection.
    /// - Output: no retained selection for this mounted scene, or no change if foreign.
    /// - What: discards only passive read authority; no persistence or active selection.
    /// - Dependencies: exact scene source lookup.
    package func clearSelection(sceneID: UUID?, bridge: DatabaseBridge) {
        guard source(sceneID: sceneID, bridge: bridge) != nil else { return }
        selection = nil
    }
}
