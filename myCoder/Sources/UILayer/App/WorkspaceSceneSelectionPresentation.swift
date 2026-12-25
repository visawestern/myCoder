import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Exact identity of the project/chat displayed by one ordinary scene.
/// Labels, model state, actions and message contents are not part of it.
package struct WorkspaceSceneSelectionScope: Sendable, Equatable {
    package let projectID: String?
    package let projectPath: String?
    package let chatID: String?
    package let chatDirectory: String?

    /// - Input: exact optional project and chat identifiers and directories.
    /// - Output: immutable scope with no inferred identity.
    /// - What: retains the supplied bytes, including explicit nil.
    /// - Dependencies: none.
    package init(projectID: String?, projectPath: String?, chatID: String?, chatDirectory: String?) {
        self.projectID = projectID
        self.projectPath = projectPath
        self.chatID = chatID
        self.chatDirectory = chatDirectory
    }

    /// - Input: two immutable scopes.
    /// - Output: true only for all four exact optional identities.
    /// - What: never accepts a canonically equivalent but byte-distinct alias.
    /// - Dependencies: sameBytes.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        sameBytes(lhs.projectID, rhs.projectID) && sameBytes(lhs.projectPath, rhs.projectPath)
            && sameBytes(lhs.chatID, rhs.chatID) && sameBytes(lhs.chatDirectory, rhs.chatDirectory)
    }

    /// - Input: two optional identities.
    /// - Output: true only for equal presence and identical UTF-8 bytes.
    /// - What: nil is not an empty identity; canonical aliases stay distinct.
    /// - Dependencies: String UTF-8.
    package static func sameBytes(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return lhs.utf8.elementsEqual(rhs.utf8)
        default: return false
        }
    }

    /// An explicit local selection must identify a real project or standalone
    /// group for a chat; it may also represent a project with no selected chat.
    package var isCompleteLocalSelection: Bool {
        let hasProject = projectID?.isEmpty == false && projectPath?.isEmpty == false
        let noProject = projectID == nil && projectPath == nil
        let hasChat = chatID?.isEmpty == false && chatDirectory?.isEmpty == false
        let noChat = chatID == nil && chatDirectory == nil
        return (hasProject && (hasChat || noChat)) || (noProject && noChat)
    }
}

/// Shell display labels are captured separately from exact action identity.
package struct WorkspaceSceneSelectionSnapshot: Equatable, Sendable {
    package let scope: WorkspaceSceneSelectionScope
    package let projectTitle: String?
    package let chatTitle: String?

    /// - Input: exact scope and optional visual labels.
    /// - Output: a presentation-only snapshot.
    /// - What: keeps labels separate from action identity.
    /// - Dependencies: WorkspaceSceneSelectionScope.
    package init(scope: WorkspaceSceneSelectionScope, projectTitle: String?, chatTitle: String?) {
        self.scope = scope
        self.projectTitle = projectTitle
        self.chatTitle = chatTitle
    }

    /// - Input: existing workspace and chat record, without reading message data.
    /// - Output: an immutable display-only snapshot.
    /// - What: copies IDs/paths exactly, with no path normalization or selection side effect.
    /// - Dependencies: Workspace, ChatSession.
    package init(workspace: Workspace?, session: ChatSession?) {
        self.init(scope: .init(projectID: workspace?.id, projectPath: workspace?.path,
                               chatID: session?.id, chatDirectory: session?.directory),
                  projectTitle: workspace?.name, chatTitle: session?.title)
    }
}

/// Separate passive ownership stamps; these are not the operational
/// selection revision. A→B→A or exact path-byte changes cannot revive a
/// delayed UI action merely because the final visible IDs match.
package struct WorkspaceSceneBackendVisit: Equatable, Sendable {
    package let projectOwnershipEpoch: UUID
    package let chatOwnershipEpoch: UInt64

    /// - Input: previous project epoch and exact old/new optional identities.
    /// - Output: unchanged epoch for identical bytes or a fresh epoch.
    /// - What: tracks project ownership without changing navigation effects.
    /// - Dependencies: exact String UTF-8 comparison.
    package static func projectEpoch(_ previous: UUID, oldID: String?, oldPath: String?,
                                     newID: String?, newPath: String?) -> UUID {
        WorkspaceSceneSelectionScope.sameBytes(oldID, newID)
            && WorkspaceSceneSelectionScope.sameBytes(oldPath, newPath) ? previous : UUID()
    }
}

extension AppState {
    /// The existing active backend selection is read, never changed, by the
    /// scene façade. All existing backend actions keep their owner and routing.
    package var workspaceSceneBackendSelection: WorkspaceSceneSelectionSnapshot {
        .init(workspace: selectedWorkspace, session: selectedSession)
    }

    package var workspaceSceneBackendVisit: WorkspaceSceneBackendVisit {
        .init(projectOwnershipEpoch: workspaceSceneProjectOwnershipEpoch,
              chatOwnershipEpoch: sessionRecords.ownershipEpoch)
    }
}

/// One scene's independent visual selection and an exact read-only owner
/// receipt. This cannot select the process backend, run a command or compose.
@MainActor
@Observable
package final class WorkspaceSceneSelectionPresentation {
    package struct Selection: Equatable, Sendable {
        package let snapshot: WorkspaceSceneSelectionSnapshot
        package let visitID: UUID
        package let sourceRevision: UUID
        package let databaseGeneration: DatabaseStartupReadReceipt?
    }

    /// A freshly presented explicit local row may replace a stale display
    /// selection after database preparation. This is not a read receipt.
    package struct LocalSelectionPermit: Sendable {
        fileprivate let ownerID: UUID
        fileprivate let retained: Selection
        fileprivate let generation: DatabaseStartupReadReceipt

        /// Only an already-current selection can preserve its old chat
        /// when the user clicks the same project again.
        package var keepsCurrentChat: Bool { retained.databaseGeneration == generation }
    }

    package let ownerID: UUID
    private let bridge: DatabaseBridge?
    package private(set) var selection: Selection?

    // A prepared SQLite receipt establishes local saved-read ownership, not
    // proof that the process backend was refreshed after replacement. Once
    // explicitly recovered from a stale generation, this holder cannot gain
    // active secondary authority, even on a later matching scope.
    private var requiresReadOnlyRecovery = false

    /// - Input: actual scene ID, its explicit bridge and the initial backend snapshot.
    /// - Output: an independent local selection owner, no global storage fallback.
    /// - What: loads no rows; only captures an initial display snapshot.
    /// - Dependencies: prepared database generation and exact scene identity.
    package init(ownerID: UUID, bridge: DatabaseBridge?, initial: WorkspaceSceneSelectionSnapshot?) {
        self.ownerID = ownerID
        self.bridge = bridge
        if let initial {
            selection = .init(snapshot: initial, visitID: UUID(), sourceRevision: UUID(),
                              databaseGeneration: bridge?.db.startupReadReceipt)
        }
    }

    /// - Input: current backend snapshot and whether this scene owns the original primary.
    /// - Output: live primary display or the secondary's retained exact selection.
    /// - What: primary behavior is unchanged; a seeded secondary need not follow another window.
    /// - Dependencies: immutable local snapshot.
    package func displayed(backend: WorkspaceSceneSelectionSnapshot,
                           isPrimary: Bool) -> WorkspaceSceneSelectionSnapshot {
        if isPrimary { return backend }
        return selection?.snapshot ?? backend
    }

    /// - Input: actual backend selection and exact mounted owner/bridge.
    /// - Output: true only when existing action surfaces may use their unchanged backend.
    /// - What: no nil-scene fallback, foreign scene, bridge or stale secondary
    ///   database generation can authorize active controls.
    /// - Dependencies: exact scope equality and prepared database receipt.
    package func allowsActiveBackend(backend: WorkspaceSceneSelectionSnapshot, sceneID: UUID?,
                                     bridge: DatabaseBridge, isPrimary: Bool) -> Bool {
        guard owns(sceneID: sceneID, bridge: bridge) else { return false }
        if isPrimary { return true }
        guard !requiresReadOnlyRecovery, let selection, let generation = bridge.db.startupReadReceipt,
              selection.databaseGeneration == generation else { return false }
        return selection.snapshot.scope == backend.scope
    }

    /// - Input: actual presentation owners, exact live scene, backend and bridge.
    /// - Output: whether the existing UI action may be admitted now.
    /// - What: only a genuinely direct mount keeps its former fallback;
    ///   ordinary detached, foreign or mismatched scopes fail closed.
    /// - Dependencies: actual live attachment receipt and exact backend scope.
    package static func admitsActiveBackend(scene: WorkspaceSceneSelectionPresentation?, sceneID: UUID?,
                                            panel: WorkspacePanelVisibilityPresentation?,
                                            backend: WorkspaceSceneSelectionSnapshot,
                                            bridge: DatabaseBridge) -> Bool {
        if scene == nil, sceneID == nil, panel == nil { return true }
        guard let scene, let panel, panel.ownerID == scene.ownerID,
              panel.livePresentationID != nil else { return false }
        return scene.allowsActiveBackend(backend: backend, sceneID: sceneID, bridge: bridge,
                                         isPrimary: panel.isPrimaryBacked)
    }

    /// - Input: live backend projection, actual scene role and exact owner/bridge.
    /// - Output: current local selection visit.
    /// - What: follows primary changes, seeds a previously unprepared secondary,
    ///   and updates only the labels of a retained matching exact selection.
    /// - Dependencies: current prepared database generation.
    package func observeBackend(_ snapshot: WorkspaceSceneSelectionSnapshot, sceneID: UUID?,
                                bridge: DatabaseBridge, isPrimary: Bool) {
        guard owns(sceneID: sceneID, bridge: bridge) else { return }
        let generation = bridge.db.startupReadReceipt
        if isPrimary || selection == nil || (selection?.databaseGeneration == nil && generation != nil) {
            install(snapshot, generation: generation)
        } else if let selection, selection.snapshot.scope == snapshot.scope,
                  selection.databaseGeneration == generation {
            install(snapshot, generation: generation)
        }
    }

    /// - Input: exact scene/bridge and its retained local display visit.
    /// - Output: a permit for a newly presented explicit row only.
    /// - What: captures current preparation even if the previous read is stale;
    ///   it grants no read or backend authority until an explicit selection.
    /// - Dependencies: exact owner, retained visit and current prepared receipt.
    package func captureLocalSelectionPermit(sceneID: UUID?, bridge: DatabaseBridge) -> LocalSelectionPermit? {
        guard owns(sceneID: sceneID, bridge: bridge), let selection,
              let generation = bridge.db.startupReadReceipt else { return nil }
        return .init(ownerID: ownerID, retained: selection, generation: generation)
    }

    /// - Input: explicit secondary row and the permit captured when it was displayed.
    /// - Output: accepted replacement local selection only for the retained visit.
    /// - What: denies old generations, scene aliases and A→B→A; installs only
    ///   the captured generation, so a concurrent reset never grants a newer one.
    /// - Dependencies: prepared receipt, exact owner and retained selection identity.
    @discardableResult
    package func selectLocal(_ snapshot: WorkspaceSceneSelectionSnapshot, sceneID: UUID?,
                             bridge: DatabaseBridge, isPrimary: Bool, permit: LocalSelectionPermit) -> Bool {
        guard !isPrimary, owns(sceneID: sceneID, bridge: bridge), permit.ownerID == ownerID,
              snapshot.scope.isCompleteLocalSelection,
              let retained = selection, retained.snapshot.scope == permit.retained.snapshot.scope,
              retained.visitID == permit.retained.visitID, retained.sourceRevision == permit.retained.sourceRevision,
              retained.databaseGeneration == permit.retained.databaseGeneration,
              bridge.db.startupReadReceipt == permit.generation else { return false }
        installLocal(snapshot, generation: permit.generation)
        return true
    }

    /// - Input: an explicit secondary sidebar row, exact scene and bridge.
    /// - Output: true only when that read-only scene selection was accepted.
    /// - What: never changes the process backend. Storage revalidates the
    ///   persisted project owner/session directory before any saved rows publish.
    /// - Dependencies: complete local scope and prepared database receipt.
    @discardableResult
    package func selectLocal(_ snapshot: WorkspaceSceneSelectionSnapshot, sceneID: UUID?,
                             bridge: DatabaseBridge, isPrimary: Bool) -> Bool {
        guard !isPrimary, owns(sceneID: sceneID, bridge: bridge),
              snapshot.scope.isCompleteLocalSelection,
              let generation = bridge.db.startupReadReceipt else { return false }
        installLocal(snapshot, generation: generation)
        return true
    }

    /// - Input: one captured local visit and exact live owner/bridge.
    /// - Output: true only for this still-current prepared selection.
    /// - What: rejects owner/bridge changes and exact A→B→A remounts.
    /// - Dependencies: selection identity, prepared database generation.
    package func isCurrent(_ captured: Selection, sceneID: UUID?, bridge: DatabaseBridge) -> Bool {
        guard owns(sceneID: sceneID, bridge: bridge), let selection,
              selection.snapshot.scope == captured.snapshot.scope,
              selection.visitID == captured.visitID, selection.sourceRevision == captured.sourceRevision,
              selection.databaseGeneration == captured.databaseGeneration,
              captured.databaseGeneration != nil else { return false }
        return bridge.db.startupReadReceipt == captured.databaseGeneration
    }

    /// - Input: captured selected chat, exact owner and optional fresh display generation.
    /// - Output: immutable passive source scope, or nil for no selected saved chat.
    /// - What: creates no active context and never substitutes a different project.
    ///   A new mounted read may choose a fresh display generation without losing the local visit.
    /// - Dependencies: current local selection receipt and PassiveVisualHistoryScope.
    package func visualScope(for captured: Selection, sceneID: UUID?, bridge: DatabaseBridge,
                             displayGeneration: UUID? = nil) -> PassiveVisualHistoryScope? {
        guard isCurrent(captured, sceneID: sceneID, bridge: bridge),
              let chat = captured.snapshot.scope.chatID, !chat.isEmpty,
              let root = captured.snapshot.scope.projectPath, !root.isEmpty,
              let directory = captured.snapshot.scope.chatDirectory, !directory.isEmpty else { return nil }
        return .init(owner: .init(windowID: ownerID, chatID: chat,
                                  displayGeneration: displayGeneration ?? captured.visitID),
                     projectRoot: root, sessionDirectory: directory, hydrationVisitID: captured.visitID,
                     sourceRevision: captured.sourceRevision)
    }

    /// - Input: offered scene and bridge.
    /// - Output: exact immutable ownership match.
    /// - What: a direct mount or unrelated database never borrows authority.
    /// - Dependencies: scene UUID and DatabaseBridge object identity.
    private func owns(sceneID: UUID?, bridge: DatabaseBridge) -> Bool {
        sceneID == ownerID && self.bridge === bridge
    }

    /// - Input: an explicitly selected local row and its proven prepared generation.
    /// - Output: local read selection, with stale generation recovery kept passive.
    /// - What: a generation replacement cannot earn active secondary authority;
    ///   matching labels or later local choices never clear this denial.
    /// - Dependencies: retained selection receipt and ordinary local installation.
    private func installLocal(_ snapshot: WorkspaceSceneSelectionSnapshot, generation: DatabaseStartupReadReceipt) {
        if let selection, selection.databaseGeneration != generation {
            requiresReadOnlyRecovery = true
        }
        install(snapshot, generation: generation)
    }

    /// - Input: new snapshot and current database generation.
    /// - Output: retained selection or a fresh exact visit and source revision.
    /// - What: a rename updates labels without invalidating identical ownership;
    ///   any actual identity/generation change rotates both tokens.
    /// - Dependencies: exact scope equality.
    private func install(_ snapshot: WorkspaceSceneSelectionSnapshot, generation: DatabaseStartupReadReceipt?) {
        if let existing = selection, existing.snapshot.scope == snapshot.scope,
           existing.databaseGeneration == generation {
            guard existing.snapshot != snapshot else { return }
            selection = .init(snapshot: snapshot, visitID: existing.visitID, sourceRevision: existing.sourceRevision,
                              databaseGeneration: generation)
            return
        }
        selection = .init(snapshot: snapshot, visitID: UUID(), sourceRevision: UUID(), databaseGeneration: generation)
    }
}
