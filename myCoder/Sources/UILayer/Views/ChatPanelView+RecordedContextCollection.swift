import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only temporary identity of a user message visit. Never serialized
/// and never used as active route, command or retry authority.
package struct ContextCollectionRecordingVisit: Equatable, Sendable {
    let sceneID: UUID
    let scope: WorkspaceSceneSelectionScope
    let backendVisit: WorkspaceSceneBackendVisit
    let feedVisitID: UUID
    let bridgeIdentity: ObjectIdentifier
    let generation: DatabaseStartupReadReceipt
}

package struct ContextCollectionRecordingOwner: Sendable {
    let visit: ContextCollectionRecordingVisit
    let messageID: Data
    let messageTimestamp: Date

    /// - Input: the actual row being written at the existing metadata boundary.
    /// - Output: true only for its exact recorded user-message identity.
    /// - What: cannot grant authority to a different row or mutate it.
    /// - Dependencies: byte-exact ID, role and original timestamp.
    func identifies(_ message: Message) -> Bool {
        message.role == .user && Data(message.id.utf8) == messageID && message.timestamp == messageTimestamp
    }
}

extension ChatPanelView {
    /// - Input: captured send session and root.
    /// - Output: exact current scene/DB observation scope or nil.
    /// - What: refuses uncertain aliases and a switched/returned visit; no storage read or mutation.
    /// - Dependencies: passive scene, backend scope, feed visit and prepared database.
    func contextCollectionRecordingVisit(sessionID: String?, projectRoot: String) -> ContextCollectionRecordingVisit? {
        let scope = appState.workspaceSceneBackendSelection.scope
        guard let sceneID = passiveScrollSceneID, let sessionID, !sessionID.isEmpty,
              WorkspaceSceneSelectionScope.sameBytes(scope.chatID, sessionID),
              WorkspaceSceneSelectionScope.sameBytes(messageStore.currentSessionID, sessionID),
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              let generation = bridge.db.startupReadReceipt else { return nil }
        if projectRoot.isEmpty {
            guard WorkspaceSceneSelectionScope.sameBytes(scope.chatDirectory, ChatSession.standaloneProjectKey),
                  scope.projectID == nil, scope.projectPath == nil else { return nil }
        } else {
            guard scope.projectID?.isEmpty == false,
                  WorkspaceSceneSelectionScope.sameBytes(scope.chatDirectory, projectRoot),
                  WorkspaceSceneSelectionScope.sameBytes(scope.projectPath, projectRoot) else { return nil }
        }
        return .init(sceneID: sceneID, scope: scope,
            backendVisit: appState.workspaceSceneBackendVisit, feedVisitID: messageStore.partsHydrationVisitID,
            bridgeIdentity: ObjectIdentifier(bridge), generation: generation)
    }

    /// - Input: the user row just appended (or selected for existing send) and captured session/root.
    /// - Output: a temporary owner tied to that exact row and current prepared visit.
    /// - What: if the selected chat, project, row or visit is uncertain, omit only the observation.
    /// - Dependencies: existing loaded user row and contextCollectionRecordingVisit.
    func contextCollectionRecordingOwner(messageID: String?, sessionID: String?,
                                          projectRoot: String) -> ContextCollectionRecordingOwner? {
        guard let messageID,
              let visit = contextCollectionRecordingVisit(sessionID: sessionID, projectRoot: projectRoot) else { return nil }
        // The ordinary feed already retains this user row. Never do a new read.
        let rows = messageStore.messages.filter { $0.id.utf8.elementsEqual(messageID.utf8) }
        guard rows.count == 1, let message = rows.first, message.role == .user else { return nil }
        return .init(visit: visit, messageID: Data(messageID.utf8), messageTimestamp: message.timestamp)
    }

    /// - Input: selection captured at request start.
    /// - Output: false if point-context preparation returned to a stale scene.
    /// - What: compare the visit as well as project and chat IDs, even on A → B → A.
    /// - Dependencies: owner recorded when the user message was appended.
    func stillOwnsPointSelection(_ prepared: DirectSendPreparationResult) -> Bool {
        guard prepared.collectionMode != .normal, let owner = prepared.collectionRecordingOwner else { return true }
        return owner.visit == contextCollectionRecordingVisit(
            sessionID: prepared.sendSessionID, projectRoot: prepared.capturedProjectRoot)
    }

    /// - Input: the sender's already-admitted project, chat and window visit.
    /// - Output: retained task observations or no facts after a context switch.
    /// - What: reject queued or returned work for a different owner, including A → B → A.
    /// - Dependencies: prepared database and workspace selection.
    func activePointSources(owner: ContextCollectionRecordingOwner, session: String,
                            root: String) async throws -> [PointTaskEvent] {
        let visit = owner.visit
        guard let userID = String(data: owner.messageID, encoding: .utf8),
              let scope = PointTaskScope(sessionID: session, projectRoot: root.isEmpty ? ChatSession.standaloneProjectKey : root,
                                         workspaceRoot: root.isEmpty ? nil : root),
              visit == contextCollectionRecordingVisit(sessionID: session, projectRoot: root) else { return [] }
        let database = appState.databaseBridge.db
        let events = try await Task.detached(priority: .userInitiated) {
            try database.pointRequestSources(scope: scope, generation: visit.generation, userID: userID)
        }.value
        guard visit == contextCollectionRecordingVisit(sessionID: session, projectRoot: root) else { return [] }
        return events
    }

    /// - Input: prepared request, with the effective mode captured before any asynchronous work.
    /// - Output: exact previous references within this chat, never a copy of older file bodies.
    /// - What: compare only the current owner's snapshots.
    /// - Dependencies: validated message, session and project identity.
    func previousPointMaterials(_ prepared: DirectSendPreparationResult) -> [PointRequestSnapshot.Material] {
        guard let session = prepared.sendSessionID else { return [] }
        for row in messageStore.messages(in: session).reversed() where row.role == .user {
            guard let snapshot = row.sendInfo?.pointRequest, snapshot.requestID != prepared.messageID,
                  snapshot.belongs(to: session, projectRoot: prepared.capturedProjectRoot,
                                   userID: row.id, prompt: row.content) else { continue }
            return snapshot.materials
        }
        return []
    }
}
