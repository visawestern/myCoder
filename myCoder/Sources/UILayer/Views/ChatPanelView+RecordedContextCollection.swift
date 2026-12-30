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

/// Exact native presentation receipt for the optional prior material order only.
struct PointMaterialPresentationStamp: Equatable, Sendable {
    let attachmentID: UUID
    let localVisitID: UUID?
    let storage: LocalCommandStorageStamp

    /// - Input: already admitted native presentation and exact captured collection visit.
    /// - Output: its attachment and storage stamp or nil, without granting authority.
    /// - What: do not borrow order across same-scene native detach/remount.
    /// - Dependencies: existing composer presentation receipt, collection owner.
    init?(presentation: ComposerCommandPresentationOwner?, visit: ContextCollectionRecordingVisit) {
        guard let presentation, presentation.sceneID == visit.sceneID,
              presentation.scope == visit.scope, presentation.backendVisit == visit.backendVisit,
              presentation.feedVisitID == visit.feedVisitID, presentation.bridgeIdentity == visit.bridgeIdentity,
              presentation.storage.generation == visit.generation else { return nil }
        attachmentID = presentation.attachmentID
        localVisitID = presentation.localVisitID
        storage = presentation.storage
    }
}

package struct ContextCollectionRecordingOwner: Sendable {
    let visit: ContextCollectionRecordingVisit
    let messageID: Data
    let messageTimestamp: Date
    let materialPresentation: PointMaterialPresentationStamp?

    /// - Input: recorded user identity and optional actual material presentation witness.
    /// - Output: same exact owner, without giving a different row/provider authority.
    /// - What: old recorded observations do not need a material witness.
    /// - Dependencies: captured visit, raw user identity and attachment receipt.
    init(visit: ContextCollectionRecordingVisit, messageID: Data, messageTimestamp: Date,
         materialPresentation: PointMaterialPresentationStamp? = nil) {
        self.visit = visit
        self.messageID = messageID
        self.messageTimestamp = messageTimestamp
        self.materialPresentation = materialPresentation
    }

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
            let marker = ChatSession.standaloneProjectKey
            let noSelection = scope.projectID == nil && scope.projectPath == nil
            let standaloneSelection = WorkspaceSceneSelectionScope.sameBytes(scope.projectID, marker)
                && WorkspaceSceneSelectionScope.sameBytes(scope.projectPath, marker)
            guard WorkspaceSceneSelectionScope.sameBytes(scope.chatDirectory, marker),
                  noSelection || standaloneSelection else { return nil }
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
        let materialPresentation = PointMaterialPresentationStamp(
            presentation: commandPresentationOwner(), visit: visit)
        return .init(visit: visit, messageID: Data(messageID.utf8), messageTimestamp: message.timestamp,
            materialPresentation: materialPresentation)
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

    /// - Input: actual current user, original compiler text, exact saved native visit and initial append metadata.
    /// - Output: original visible current user row only; no history receipt lookup.
    /// - What: refuse stale, retries with older metadata, and unacknowledged user rows.
    /// - Dependencies: admitted owner, retained current feed and actual storage stamp.
    private func pointMaterialCurrentHuman(_ prepared: DirectSendPreparationResult,
                                           scope: OrdinaryStoredHistoryScope,
                                           recording: ContextCollectionRecordingOwner,
                                           bridge: DatabaseBridge, rawAuthoredText: String) -> Message? {
        guard prepared.collectionMode != .normal, let session = prepared.sendSessionID,
              session.utf8.elementsEqual(scope.owner.sessionID.utf8),
              let id = prepared.appendedUserMessageID, Data(id.utf8) == recording.messageID,
              bridge === appState.databaseBridge, ObjectIdentifier(bridge) == recording.visit.bridgeIdentity,
              scope.storage.generation == recording.visit.generation,
              let presentation = recording.materialPresentation, presentation.storage == scope.storage,
              PointMaterialPresentationStamp(presentation: commandPresentationOwner(), visit: recording.visit) == presentation,
              bridge.db.localCommandStorageStamp(expectedGeneration: scope.storage.generation) == scope.storage,
              recording.visit == contextCollectionRecordingVisit(sessionID: session,
                  projectRoot: prepared.capturedProjectRoot),
              !messageStore.hasUnsavedHistoryChanges else { return nil }
        let root = prepared.capturedProjectRoot.isEmpty ? ChatSession.standaloneProjectKey : prepared.capturedProjectRoot
        guard scope.owner.storedProjectID.utf8.elementsEqual(root.utf8),
              scope.owner.storedDirectory.utf8.elementsEqual(root.utf8) else { return nil }
        let matches = messageStore.messages(in: session).filter(recording.identifies)
        guard matches.count == 1, let row = matches.first, row.sendInfo == prepared.earlySendInfo,
              row.sendInfo?.pointRequest == nil,
              row.content.utf8.elementsEqual(rawAuthoredText.utf8) else { return nil }
        return row
    }

    /// - Input: actual captured saved point request, original compiler text and current initial row.
    /// - Output: verified prior persisted compiled-material digest order, or no prior.
    /// - What: use bounded Storage metadata receipt instead of the lazy visible feed.
    ///   Compare current fresh material only, never reconstruct old bodies or KV hits.
    /// - Dependencies: exact saved scope, actor visit and Storage receipt read.
    func previousPointMaterials(_ prepared: DirectSendPreparationResult,
                                rawAuthoredText: String) async -> [PointRequestSnapshot.Material] {
        guard !Task.isCancelled, let scope = prepared.ordinaryPredecessorScope,
              let recording = prepared.collectionRecordingOwner,
              let bridge = messageStore.dbBridge as? DatabaseBridge,
              let human = pointMaterialCurrentHuman(prepared, scope: scope, recording: recording,
                  bridge: bridge, rawAuthoredText: rawAuthoredText)
        else { return [] }
        do {
            let materials = try await bridge.preparePreviousPointMaterialReceipt(owner: scope.owner,
                expectedStorage: scope.storage, currentUserID: human.id, rawAuthoredText: rawAuthoredText,
                currentRequestID: prepared.messageID, mode: prepared.collectionMode)
            guard !Task.isCancelled,
                  let current = pointMaterialCurrentHuman(prepared, scope: scope, recording: recording,
                  bridge: bridge, rawAuthoredText: rawAuthoredText),
                  current.content.utf8.elementsEqual(human.content.utf8) else { return [] }
            return materials
        } catch {
            // Missing or invalid old ordering evidence is never permission
            // to restore a prior visible or persisted body.
            return []
        }
    }
}
