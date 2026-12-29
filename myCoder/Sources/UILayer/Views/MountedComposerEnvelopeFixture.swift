#if DEBUG
import Foundation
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
        package let before: MountedLocalComposerFixture.Draft
        package let afterRejected: MountedLocalComposerFixture.Draft
        package let afterAccepted: MountedLocalComposerFixture.Draft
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
        return Receipt(denied: denied, completedTaskAllowed: completedTaskAllowed,
                       before: before, afterRejected: afterRejected,
                       afterAccepted: MountedLocalComposerFixture.Draft(panel: panel))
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
