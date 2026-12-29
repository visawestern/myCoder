import Foundation
import MyCoderCore
import MyCoderServices

extension ChatPanelView {
    /// - Input: the actual mounted recipient and its draft/feed state.
    /// - Output: its existing exact owner only when it can accept a command.
    /// - What: deny stale draft or feed, restoration, queued edits, busy context/turn and foreign ownership.
    /// - Dependencies: commandPresentationOwner, draft owner identity and existing send readiness.
    func composerCommandRecipientOwner() -> ComposerCommandPresentationOwner? {
        let chat = messageStore.currentSessionID
        let environment = appState.environment
        guard !appState.isLoading, !appState.isCompilingContext, !messageStore.isLoadingMessages,
              !isRestoringDraft, pendingDraftHydration == nil, unresolvedDraftHydration == nil,
              queuedEditSessionID == nil, !composerHoldsQueuedMessage,
              environment.turnPhases.phase(for: chat)?.isActive != true,
              !environment.workspaceActivity.hasReservation(chat, for: environment.turnPhases),
              chat.map({ !environment.headlessTurns.isRunning($0) }) ?? true,
              WorkspaceSceneSelectionScope.sameBytes(chat, draftComposerSessionID) else {
            return nil
        }
        // A genuinely fresh, empty composer may have nil session/draft IDs;
        // commandPresentationOwner still checks exact scene, backend and DB.
        return commandPresentationOwner()
    }

    /// - Input: one local notification from the originally targeted environment.
    /// - Output: the existing inert command request, or nil.
    /// - What: validate the shared envelope/recipient owner without granting native admission or sending.
    /// - Dependencies: exact object identity and live composerCommandRecipientOwner.
    func verifiedComposerCommandRequest(from note: Notification) -> ComposerCommandRequest? {
        guard note.name == .composerCommand,
              let origin = note.object as? AppEnvironment, origin === appState.environment,
              let envelope = note.userInfo?["envelope"] as? ComposerCommandEnvelope,
              let owner = composerCommandRecipientOwner() else { return nil }
        return envelope.request(for: owner.sceneID, attachment: owner.attachmentID,
            currentVisit: owner.backendVisit, currentBridge: owner.bridgeIdentity, currentStorage: owner.storage)
    }

    /// - Input: the existing production NotificationCenter callback.
    /// - Output: a direct local command only after actual key-window and recipient admission.
    /// - What: verify the live native attachment again; synthetic validation never replaces this key guard.
    /// - Dependencies: composerCommandSceneAttachment, verifiedComposerCommandRequest and receiveCommand.
    func receiveComposerCommandNotification(_ note: Notification) {
        guard let active = appState.composerCommandSceneAttachment(), active.sceneID == passiveScrollSceneID,
              active.attachmentID == workspacePanelVisibility?.livePresentationID,
              let request = verifiedComposerCommandRequest(from: note) else { return }
        receiveCommand(request)
    }
}
