#if DEBUG
import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Fixed opt-in evidence for actual envelope validation and direct local draft receipt.
/// It never simulates a key window, posts a notification, sends a model or runs a command.
@MainActor
package enum MountedComposerEnvelopeFixture {
    package struct Receipt {
        package let denied: [String: Bool]
        package let completedTaskAllowed: Bool
        package let initialResolvedTypingAllowed: Bool
        package let before: MountedLocalComposerFixture.Draft
        package let afterRejected: MountedLocalComposerFixture.Draft
        package let afterAccepted: MountedLocalComposerFixture.Draft
        package let pendingHydration: PendingHydration
    }

    package struct PendingHydration {
        package let deniedWhileReading: Bool
        package let staleCompletionPreserved: Bool
        package let staleSameVisitEditorDenied: Bool
        package let expectedFileNames: [String]
        package let expectedImagePayloads: [String]
        package let finish: @MainActor () async -> HydrationResult?
    }

    package struct HydrationResult {
        package let restored: MountedLocalComposerFixture.Draft
        package let afterInsertion: MountedLocalComposerFixture.Draft
        package let staleReadDenied: Bool
        package let staleResolvedEditorDenied: Bool
        package let failedReadDenied: Bool
        package let attachmentsOnlyRetained: Bool
        package let explicitEditorUnlocked: Bool
        package let resolvedEditorTypingRetained: Bool
        package let staleStorageEditorDenied: Bool
    }

    /// - Input: the caller's matching installed synthetic composer and exact in-memory owner.
    /// - Output: denied foreign/stale/busy cases and one current direct draft receipt.
    /// - What: actual native callback rejects non-key; shared value validation never substitutes for key admission.
    /// - Dependencies: fixed test mode, current recipient owner, existing local receiveCommand.
    static func exercise(_ panel: ChatPanelView, state: AppState, bridge: DatabaseBridge,
                         defaults: UserDefaults, namespace: URL, sessionID: String,
                         completedTask: Task<Void, Never>?) -> Receipt? {
        guard TestRunDetector.isRunningTests,
              ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1",
              ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1",
              AppLog.scopedTestLogDestination != nil, panel.appState === state,
              state.defaults === defaults, state.databaseBridge === bridge,
              (panel.messageStore.dbBridge as? DatabaseBridge) === bridge,
              state.environment.drafts.hasExplicitDatabaseOwner(bridge.db), bridge.db.isInMemory,
              bridge.db.dbPath == ":memory:", bridge.projectHomeDirectory == namespace,
              namespace.lastPathComponent.hasPrefix("mycoder-local-composer-fixture-"),
              namespace.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL,
              state.selectedWorkspace == nil, state.selectedProviderID.isEmpty && state.selectedModel.isEmpty,
              !state.serverConnected, state.selectedSession?.id == sessionID,
              panel.messageStore.currentSessionID == sessionID, panel.draftComposerSessionID == sessionID,
              let completedTask, let owner = panel.composerCommandRecipientOwner(), owner.scope.chatID == sessionID else { return nil }
        panel.messageText = "Retained synthetic envelope draft"
        let before = MountedLocalComposerFixture.Draft(panel: panel)
        let valid = envelope(owner)
        let note = notification(valid, environment: state.environment)
        // A preselected normal panel can mount with its feed already set,
        // before the draft owner is assigned. Ordinary text input must still
        // work, but external command admission remains owner-denied.
        panel.draftComposerSessionID = nil
        let initialBinding = panel.draftTextEditingBinding
        initialBinding.wrappedValue = "Initial resolved synthetic editor input"
        let initiallyEdited = MountedLocalComposerFixture.Draft(panel: panel)
        let initialResolvedTypingAllowed = panel.draftComposerSessionID == nil
            && panel.pendingDraftHydration == nil && panel.unresolvedDraftHydration == nil
            && initiallyEdited.text == "Initial resolved synthetic editor input"
            && initiallyEdited.fileIDs == before.fileIDs && initiallyEdited.fileNames == before.fileNames
            && initiallyEdited.imageIDs == before.imageIDs && initiallyEdited.imagePayloads == before.imagePayloads
            && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.draftComposerSessionID = sessionID
        panel.messageText = before.text
        guard var denied = foreignDenials(panel, owner: owner, state: state, bridge: bridge,
                                         defaults: defaults, namespace: namespace),
              let busy = busyDenials(panel, note: note, state: state, sessionID: sessionID, before: before),
              let stale = staleDenials(panel, note: note, state: state, sessionID: sessionID, before: before),
              let freshOwner = panel.composerCommandRecipientOwner() else { return nil }
        denied.merge(busy) { _, new in new }
        denied.merge(stale) { _, new in new }
        let currentNote = notification(envelope(freshOwner), environment: state.environment)
        panel.receiveComposerCommandNotification(currentNote)
        denied["non-key-callback"] = MountedLocalComposerFixture.Draft(panel: panel) == before
        let afterRejected = MountedLocalComposerFixture.Draft(panel: panel)
        // The native test has awaited this inert Task before supplying it.
        // Ordinary successful turns can retain a completed Task reference.
        panel.currentTask = completedTask
        defer { panel.currentTask = nil }
        let completedTaskAllowed = panel.composerCommandRecipientOwner() != nil
        guard let request = panel.verifiedComposerCommandRequest(from: currentNote), request.insertsDraft else { return nil }
        // The fixture calls the real direct draft recipient only with a
        // current verified value, not a positive key-window notification.
        panel.receiveCommand(request)
        let afterAccepted = MountedLocalComposerFixture.Draft(panel: panel)
        guard let hydration = beginHydration(panel, note: currentNote, bridge: bridge, sessionID: sessionID) else { return nil }
        return Receipt(denied: denied, completedTaskAllowed: completedTaskAllowed,
                       initialResolvedTypingAllowed: initialResolvedTypingAllowed, before: before, afterRejected: afterRejected,
                       afterAccepted: afterAccepted, pendingHydration: hydration)
    }

    /// - Input: already admitted synthetic composer, fixed draft request and in-memory bridge.
    /// - Output: immediate denial, successor-read ownership and later restoration receipt.
    /// - What: start two actual SQLite draft reads on the same actor; the first
    ///   cannot unlock the newer read. Only after hydration can the fixed draft be inserted.
    /// - Dependencies: loadDraft, finishDraftHydration, ChatDraftPayload and exact prior fixture admission.
    private static func beginHydration(_ panel: ChatPanelView, note: Notification, bridge: DatabaseBridge,
                                       sessionID: String) -> PendingHydration? {
        let prior = MountedLocalComposerFixture.Draft(panel: panel)
        let payload = ChatDraftPayload.encode(images: panel.attachmentStore.attachedImages,
                                             files: panel.attachmentStore.attachedFiles)
        let persisted = "Existing saved synthetic draft"
        do {
            guard let payload, try bridge.db.setSessionDraft(sessionId: sessionID,
                text: persisted, attachmentsJSON: payload) else { return nil }
        } catch { return nil }
        // A reselected synthetic chat displays an empty placeholder until
        // the real writer read completes. Both calls remain on the main actor.
        panel.draftComposerSessionID = nil
        panel.loadDraft(for: sessionID)
        guard let first = panel.pendingDraftHydration else { return nil }
        let firstBinding = panel.draftTextEditingBinding
        let placeholder = MountedLocalComposerFixture.Draft(panel: panel)
        let envelopeDenied = panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        let denied = envelopeDenied && placeholder.text.isEmpty && placeholder.fileIDs.isEmpty
            && placeholder.imageIDs.isEmpty && MountedLocalComposerFixture.Draft(panel: panel) == placeholder
        panel.loadDraft(for: sessionID)
        guard let successor = panel.pendingDraftHydration, successor != first,
              successor.backendVisit == first.backendVisit, successor.feedVisit == first.feedVisit,
              successor.bridgeIdentity == first.bridgeIdentity, successor.storage == first.storage else { return nil }
        firstBinding.wrappedValue = "Retired same-visit editor cannot replace the successor draft read"
        let sameVisitEditorDenied = panel.pendingDraftHydration == successor
            && panel.unresolvedDraftHydration == successor
            && MountedLocalComposerFixture.Draft(panel: panel) == placeholder
            && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.finishDraftHydration(first)
        let stalePreserved = panel.pendingDraftHydration == successor
            && panel.verifiedComposerCommandRequest(from: note) == nil
        // A failed completion must also keep the command receiver closed.
        // The scheduled old read is now logically retired; no artificial DB mutation.
        panel.finishDraftHydration(successor)
        let failedDenied = panel.pendingDraftHydration == nil
            && panel.unresolvedDraftHydration == successor
            && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.loadDraft(for: sessionID)
        guard let staleRead = panel.pendingDraftHydration,
              let original = panel.appState.selectedSession else { return nil }
        let previousBinding = panel.draftTextEditingBinding
        panel.appState.selectedSession = ChatSession(id: "synthetic-hydration-other-\(UUID().uuidString)",
                                                      title: "Other synthetic hydration", directory: "")
        panel.appState.selectedSession = original
        return PendingHydration(deniedWhileReading: denied, staleCompletionPreserved: stalePreserved,
            staleSameVisitEditorDenied: sameVisitEditorDenied, expectedFileNames: prior.fileNames, expectedImagePayloads: prior.imagePayloads, finish: {
                guard await waitForRead(panel), panel.unresolvedDraftHydration == staleRead,
                      let owner = panel.commandPresentationOwner() else { return nil }
                let freshNote = notification(envelope(owner), environment: panel.appState.environment)
                previousBinding.wrappedValue = "Retired editor cannot replace the current placeholder"
                let staleDenied = panel.verifiedComposerCommandRequest(from: freshNote) == nil
                    && panel.messageText.isEmpty && panel.unresolvedDraftHydration == staleRead
                // This binding is from the same current native/feed/storage
                // owner, but belongs to the earlier read's editor epoch.
                let retiredResolvedBinding = panel.draftTextEditingBinding
                panel.loadDraft(for: sessionID)
                guard await waitForRead(panel), panel.unresolvedDraftHydration == nil,
                      panel.messageText == persisted, panel.commandPresentationOwner() == owner,
                      let request = panel.verifiedComposerCommandRequest(from: freshNote), request.insertsDraft else { return nil }
                let restored = MountedLocalComposerFixture.Draft(panel: panel)
                retiredResolvedBinding.wrappedValue = "Retired same-visit editor cannot overwrite restored input"
                let staleResolvedDenied = MountedLocalComposerFixture.Draft(panel: panel) == restored
                    && panel.pendingDraftHydration == nil && panel.unresolvedDraftHydration == nil
                panel.receiveCommand(request)
                let afterInsertion = MountedLocalComposerFixture.Draft(panel: panel)

                panel.loadDraft(for: sessionID)
                guard let attachmentRead = panel.pendingDraftHydration else { return nil }
                panel.attachmentStore.replaceFiles([FileInfo(name: "new-synthetic-attachment.swift", type: .swift)])
                let edited = MountedLocalComposerFixture.Draft(panel: panel)
                guard await waitForRead(panel) else { return nil }
                let attachmentsOnlyRetained = MountedLocalComposerFixture.Draft(panel: panel) == edited
                    && panel.unresolvedDraftHydration == attachmentRead
                    && panel.verifiedComposerCommandRequest(from: freshNote) == nil
                let binding = panel.draftTextEditingBinding
                binding.wrappedValue = "Explicit synthetic editor input"
                let unlocked = panel.unresolvedDraftHydration == nil
                    && panel.verifiedComposerCommandRequest(from: freshNote) != nil
                    && panel.messageText == "Explicit synthetic editor input"
                    && panel.attachmentStore.attachedFiles.map(\.id) == edited.fileIDs
                // The same current editor keeps working normally after it
                // establishes the draft baseline.
                binding.wrappedValue = "Further resolved synthetic editor input"
                let resolvedTyping = panel.unresolvedDraftHydration == nil
                    && panel.pendingDraftHydration == nil
                    && panel.messageText == "Further resolved synthetic editor input"
                    && panel.attachmentStore.attachedFiles.map(\.id) == edited.fileIDs
                    && panel.attachmentStore.attachedImages.map(\.id) == edited.imageIDs
                guard let staleStorageEditorDenied = await verifyStorageEpoch(panel, bridge: bridge,
                    sessionID: sessionID) else { return nil }
                return HydrationResult(restored: restored, afterInsertion: afterInsertion,
                    staleReadDenied: staleDenied, staleResolvedEditorDenied: staleResolvedDenied,
                    failedReadDenied: failedDenied, attachmentsOnlyRetained: attachmentsOnlyRetained, explicitEditorUnlocked: unlocked,
                    resolvedEditorTypingRetained: resolvedTyping, staleStorageEditorDenied: staleStorageEditorDenied)
            })
    }

    /// - Input: exact previously admitted synthetic panel and its in-memory DB only.
    /// - Output: whether an old editor cannot alter a successor storage generation's visible draft.
    /// - What: reset the synthetic same-handle schema at the end of the fixture, then deny the old
    ///   binding even though the chat/feed/bridge identity did not change; let the read settle.
    /// - Dependencies: DatabaseManager.reset, exact schema stamp and draftTextEditingBinding.
    private static func verifyStorageEpoch(_ panel: ChatPanelView, bridge: DatabaseBridge,
                                           sessionID: String) async -> Bool? {
        guard bridge.db.isInMemory, bridge.db.dbPath == ":memory:",
              panel.appState.databaseBridge === bridge, panel.messageStore.messages.isEmpty else { return nil }
        do {
            guard try bridge.db.getMessagesBySession(sessionId: sessionID).isEmpty else { return nil }
        } catch { return nil }
        panel.loadDraft(for: sessionID)
        guard let read = panel.pendingDraftHydration, let beforeStorage = read.storage else { return nil }
        let preResetBinding = panel.draftTextEditingBinding
        let before = MountedLocalComposerFixture.Draft(panel: panel)
        do { try bridge.db.reset() } catch { return nil }
        guard bridge.db.localCommandStorageStamp(expectedGeneration: beforeStorage.generation) == nil,
              let generation = bridge.db.startupReadReceipt, generation != beforeStorage.generation,
              let afterStorage = bridge.db.localCommandStorageStamp(expectedGeneration: generation),
              afterStorage != beforeStorage else { return nil }
        preResetBinding.wrappedValue = "Retired storage editor cannot replace the synthetic draft"
        let denied = panel.pendingDraftHydration == read && panel.unresolvedDraftHydration == read
            && MountedLocalComposerFixture.Draft(panel: panel) == before
        guard await waitForRead(panel) else { return nil }
        return denied && panel.unresolvedDraftHydration == read
            && MountedLocalComposerFixture.Draft(panel: panel) == before
    }

    /// - Input: exact previously admitted synthetic panel.
    /// - Output: true once its actual asynchronous writer read has settled.
    /// - What: bounded wait on the installed state, no clock or provider substitution.
    /// - Dependencies: pendingDraftHydration and Task.sleep.
    private static func waitForRead(_ panel: ChatPanelView) async -> Bool {
        for _ in 0..<120 {
            if panel.pendingDraftHydration == nil { return true }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
        }
        return panel.pendingDraftHydration == nil
    }

    /// - Input: an exact synthetic recipient with optional deliberately foreign values.
    /// - Output: the fixed draft-only envelope.
    /// - What: constructs no actual sender or native admission.
    /// - Dependencies: ComposerCommandEnvelope and existing owner receipt.
    private static func envelope(_ owner: ComposerCommandPresentationOwner, scene: UUID? = nil,
                                 attachment: UUID? = nil, visit: WorkspaceSceneBackendVisit? = nil,
                                 bridge: ObjectIdentifier? = nil, storage: LocalCommandStorageStamp? = nil)
        -> ComposerCommandEnvelope {
        .init(originSceneID: scene ?? owner.sceneID, attachmentID: attachment ?? owner.attachmentID,
            backendVisit: visit ?? owner.backendVisit, bridgeIdentity: bridge ?? owner.bridgeIdentity,
            storage: storage ?? owner.storage, action: .draft("/explain "))
    }

    /// - Input: fixed request and exact synthetic environment.
    /// - Output: local value shaped like the real observer notification.
    /// - What: never posts it into global NotificationCenter.
    /// - Dependencies: existing composerCommand notification format.
    private static func notification(_ envelope: ComposerCommandEnvelope, environment: AppEnvironment) -> Notification {
        Notification(name: .composerCommand, object: environment, userInfo: ["envelope": envelope])
    }

    /// - Input: one exact mounted owner and synthetic database/defaults.
    /// - Output: each independently mismatched envelope is denied.
    /// - What: no actual foreign command delivery or provider connection.
    /// - Dependencies: shared verifiedComposerCommandRequest, exact receipt fields.
    private static func foreignDenials(_ panel: ChatPanelView, owner: ComposerCommandPresentationOwner,
                                       state: AppState, bridge: DatabaseBridge, defaults: UserDefaults,
                                       namespace: URL) -> [String: Bool]? {
        let foreignDB = DatabaseManager.createInMemory()
        guard foreignDB.isInMemory, let generation = foreignDB.startupReadReceipt,
              let stamp = foreignDB.localCommandStorageStamp(expectedGeneration: generation) else { return nil }
        let foreignBridge = DatabaseBridge(db: foreignDB, projectHomeDirectory: namespace.appendingPathComponent("foreign"))
        let foreignEnvironment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: foreignBridge,
            workspaceServices: WorkspaceSharedServices(database: foreignDB))
        let anotherVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(),
                                                       chatOwnershipEpoch: owner.backendVisit.chatOwnershipEpoch)
        let offers: [(String, ComposerCommandEnvelope, AppEnvironment)] = [
            ("foreign-scene", envelope(owner, scene: UUID()), state.environment),
            ("retired-attachment", envelope(owner, attachment: UUID()), state.environment),
            ("foreign-visit", envelope(owner, visit: anotherVisit), state.environment),
            ("foreign-bridge", envelope(owner, bridge: ObjectIdentifier(foreignBridge)), state.environment),
            ("foreign-storage", envelope(owner, storage: stamp), state.environment),
            ("foreign-environment", envelope(owner), foreignEnvironment)
        ]
        return Dictionary(uniqueKeysWithValues: offers.map { name, offer, origin in
            (name, panel.verifiedComposerCommandRequest(from: notification(offer, environment: origin)) == nil)
        })
    }

    /// - Input: current synthetic chat, fixed request and before-draft.
    /// - Output: actual loading and sibling reservation deny both envelope/direct recipient.
    /// - What: only flips existing in-memory state and releases it; starts no real turn.
    /// - Dependencies: AppState context status, WorkspaceActivity and real receiveCommand.
    private static func busyDenials(_ panel: ChatPanelView, note: Notification, state: AppState,
                                    sessionID: String, before: MountedLocalComposerFixture.Draft) -> [String: Bool]? {
        state.beginContextCompilation(sessionID: sessionID)
        let compiling = state.isCompilingContext && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        let compilingPreserved = MountedLocalComposerFixture.Draft(panel: panel) == before
        state.endContextCompilation(sessionID: sessionID)
        let local = state.environment.turnPhases
        guard let localReservation = state.environment.workspaceActivity.reserve(sessionID, for: local) else { return nil }
        let localBusy = state.environment.workspaceActivity.hasReservation(sessionID, for: local)
            && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        let localPreserved = MountedLocalComposerFixture.Draft(panel: panel) == before
        state.environment.workspaceActivity.release(sessionID, token: localReservation)
        let unrelated = "synthetic-unrelated-reservation"
        guard let unrelatedReservation = state.environment.workspaceActivity.reserve(unrelated, for: local) else {
            return nil
        }
        let unrelatedAllowed = panel.verifiedComposerCommandRequest(from: note) != nil
        state.environment.workspaceActivity.release(unrelated, token: unrelatedReservation)
        let sibling = TurnPhaseCenter()
        guard let reservation = state.environment.workspaceActivity.reserve(sessionID, for: sibling) else { return nil }
        defer { state.environment.workspaceActivity.release(sessionID, token: reservation) }
        let reserved = state.environment.isBusyInAnotherWindow(sessionID)
            && panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        return ["compiling": compiling && compilingPreserved,
                "local-reservation": localBusy && localPreserved,
                "unrelated-reservation-does-not-block": unrelatedAllowed,
                "sibling-reservation": reserved && MountedLocalComposerFixture.Draft(panel: panel) == before]
    }

    /// - Input: exact original synthetic chat and its fixed request/draft.
    /// - Output: stale draft/feed and real backend A-to-B-to-A rejection.
    /// - What: direct record setters and state only; no ordinary navigation, Git, provider or history load.
    /// - Dependencies: draftComposerSessionID, MessageStore and existing backend visit.
    private static func staleDenials(_ panel: ChatPanelView, note: Notification, state: AppState,
                                     sessionID: String, before: MountedLocalComposerFixture.Draft) -> [String: Bool]? {
        guard let original = state.selectedSession, original.id == sessionID else { return nil }
        let otherID = "synthetic-envelope-other-\(UUID().uuidString)"
        panel.draftComposerSessionID = otherID
        let staleDraft = panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        let draftPreserved = MountedLocalComposerFixture.Draft(panel: panel) == before
        panel.draftComposerSessionID = sessionID
        panel.messageStore.currentSessionID = otherID
        let staleFeed = panel.verifiedComposerCommandRequest(from: note) == nil
        panel.receiveCommand(.draft("/explain "))
        let feedPreserved = MountedLocalComposerFixture.Draft(panel: panel) == before
        panel.messageStore.currentSessionID = sessionID
        let initialVisit = state.workspaceSceneBackendVisit
        state.selectedSession = ChatSession(id: otherID, title: "Synthetic foreign visit", directory: "")
        state.selectedSession = original
        let staleVisit = state.workspaceSceneBackendVisit != initialVisit
            && panel.verifiedComposerCommandRequest(from: note) == nil
        return ["stale-draft": staleDraft && draftPreserved, "stale-feed": staleFeed && feedPreserved,
                "backend-ABA": staleVisit && MountedLocalComposerFixture.Draft(panel: panel) == before]
    }
}
#endif
