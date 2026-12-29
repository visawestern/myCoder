import AppKit
import Foundation
import MyCoderStorage

/// Passive, exact native-window evidence for existing action admission. This
/// registry never resolves a command destination; the existing AppWindowRegistry
/// still owns that. An ambiguous or stale presentation can only deny admission.
@MainActor
package final class WorkspaceSceneActionAdmissionRegistry {
    @MainActor
    private final class Entry {
        weak var window: NSWindow?
        weak var attachment: NSView?
        weak var stateOwner: AnyObject?
        weak var selection: WorkspaceSceneSelectionPresentation?
        weak var panel: WorkspacePanelVisibilityPresentation?
        let id: UUID

        /// - Input: exact native and scene owner identities with their epoch.
        /// - Output: a weak, non-operational admission record.
        /// - What: retains only the immutable attachment ID.
        /// - Dependencies: weak object identities.
        init(window: NSWindow, attachment: NSView, stateOwner: AnyObject,
             selection: WorkspaceSceneSelectionPresentation, panel: WorkspacePanelVisibilityPresentation, id: UUID) {
            self.window = window
            self.attachment = attachment
            self.stateOwner = stateOwner
            self.selection = selection
            self.panel = panel
            self.id = id
        }
    }

    private var entries: [ObjectIdentifier: [UUID: Entry]] = [:]

    package init() {}

    /// - Input: exact attached native view/window, scene holders, state and attachment epoch.
    /// - Output: one independently revocable passive admission record.
    /// - What: concurrent SwiftUI replacement attachments remain distinguishable;
    ///   the older attachment cannot overwrite or clear a newer one.
    /// - Dependencies: native window and scene object identity.
    package func attach(window: NSWindow, attachment: NSView, stateOwner: AnyObject,
                        selection: WorkspaceSceneSelectionPresentation,
                        panel: WorkspacePanelVisibilityPresentation, attachmentID: UUID) {
        guard attachment.window === window, selection.ownerID == panel.ownerID else { return }
        prune()
        let key = ObjectIdentifier(window)
        entries[key, default: [:]][attachmentID] = Entry(window: window, attachment: attachment,
            stateOwner: stateOwner, selection: selection, panel: panel, id: attachmentID)
    }

    /// - Input: exact former native window and attachment epoch.
    /// - Output: that one revoked record.
    /// - What: a stale teardown never removes another scene's attachment.
    /// - Dependencies: native window identity and attachment ID.
    package func detach(window: NSWindow, attachmentID: UUID) {
        let key = ObjectIdentifier(window)
        guard let existing = entries[key]?[attachmentID], existing.window === window else { return }
        entries[key]?.removeValue(forKey: attachmentID)
        if entries[key]?.isEmpty == true { entries.removeValue(forKey: key) }
    }

    /// - Input: native key-window candidate.
    /// - Output: whether an ordinary workspace is still attached to this exact window.
    /// - What: retained closed/hidden attachments remain known; absence cannot
    ///   manufacture a native responder destination or identify a different window.
    /// - Dependencies: weak exact window and native view identity.
    package func hasWorkspaceAttachment(for window: NSWindow) -> Bool {
        !attachedEntries(for: window).isEmpty
    }

    /// - Input: actual resolved native window and existing active state.
    /// - Output: true only for one live, exact scene that matches the backend.
    /// - What: ambiguous mount, hidden/closed, foreign state/owner, stale
    ///   generation or mismatched secondary cannot admit an existing action.
    /// - Dependencies: exact native attachment, scene selection and panel visibility receipt.
    package func allowsActiveBackend(for window: NSWindow, state: AppState) -> Bool {
        allowsActiveBackend(for: window, stateOwner: state, backend: state.workspaceSceneBackendSelection,
                            bridge: state.databaseBridge)
    }

    /// - Input: exact offered state identity, current backend projection and bridge.
    /// - Output: true only for the one attached live scene owner and scope.
    /// - What: shared comparison for the actual AppState wrapper and isolated native fixtures;
    ///   it grants no destination or operation.
    /// - Dependencies: exact attached native view and scene/bridge ownership.
    package func allowsActiveBackend(for window: NSWindow, stateOwner: AnyObject,
                                     backend: WorkspaceSceneSelectionSnapshot, bridge: DatabaseBridge) -> Bool {
        let attached = attachedEntries(for: window)
        guard attached.count == 1, let entry = attached.first, entry.stateOwner === stateOwner,
              let selection = entry.selection, let panel = entry.panel,
              selection.ownerID == panel.ownerID, panel.isLiveAttachment(entry.id) else { return false }
        return selection.allowsActiveBackend(backend: backend, sceneID: panel.ownerID, bridge: bridge,
                                             isPrimary: panel.isPrimaryBacked)
    }

    /// - Input: native window and existing active AppState.
    /// - Output: the already-admitted scene's exact identity, or nil.
    /// - What: bind a local composer notification to a single scene without granting admission.
    /// - Dependencies: exact active backend admission and the attached presentation.
    package func activeBackendSceneID(for window: NSWindow, state: AppState) -> UUID? {
        guard allowsActiveBackend(for: window, state: state) else { return nil }
        return attachedEntries(for: window).first?.panel?.ownerID
    }

    /// - Input: native window and already-existing active AppState.
    /// - Output: one admitted scene identity with its exact live presentation epoch, or nil.
    /// - What: after native attachment admission, bind the same visibility receipt used by the composer.
    /// - Dependencies: existing active backend admission and attached entry.
    package func activeBackendSceneAttachment(for window: NSWindow, state: AppState)
        -> (sceneID: UUID, attachmentID: UUID)? {
        guard allowsActiveBackend(for: window, state: state),
              let entry = attachedEntries(for: window).first, let panel = entry.panel,
              let presentation = panel.livePresentationID else { return nil }
        return (panel.ownerID, presentation)
    }

    /// - Input: exact window and actual resolved state.
    /// - Output: true only for its admitted original primary presentation.
    /// - What: shared process modal flags must never be activated by a secondary.
    /// - Dependencies: exact ordinary admission and retained primary role.
    package func allowsPrimaryPresentation(for window: NSWindow, state: AppState) -> Bool {
        allowsPrimaryPresentation(for: window, stateOwner: state, backend: state.workspaceSceneBackendSelection,
                                  bridge: state.databaseBridge)
    }

    /// - Input: exact window, state identity, backend snapshot and bridge.
    /// - Output: whether the admitted native scene is the original primary.
    /// - What: shares the same comparison in production and isolated fixtures.
    /// - Dependencies: exact active backend admission.
    package func allowsPrimaryPresentation(for window: NSWindow, stateOwner: AnyObject,
                                           backend: WorkspaceSceneSelectionSnapshot, bridge: DatabaseBridge) -> Bool {
        guard allowsActiveBackend(for: window, stateOwner: stateOwner, backend: backend, bridge: bridge),
              let entry = attachedEntries(for: window).first else { return false }
        return entry.panel?.isPrimaryBacked == true
    }

    /// - Input: candidate native window.
    /// - Output: exact still-attached records for that window only.
    /// - What: rejects detached/deallocated views even before teardown callbacks.
    /// - Dependencies: native NSView.window and object identity.
    private func attachedEntries(for window: NSWindow) -> [Entry] {
        (entries[ObjectIdentifier(window)] ?? [:]).values.filter {
            $0.window === window && $0.attachment?.window === window
        }
    }

    /// - Input: no retained records for deallocated native objects.
    /// - Output: a compact weak registry.
    /// - What: never turns stale native identity into current authority.
    /// - Dependencies: weak window and attachment references.
    private func prune() {
        entries = entries.compactMapValues { records in
            let live = records.filter { $0.value.window != nil && $0.value.attachment != nil }
            return live.isEmpty ? nil : live
        }
    }
}
