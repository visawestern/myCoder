import Foundation
import MyCoderCore
import MyCoderStorage

/// The normal/direct route carries this input explicitly. A point or routed
/// request does not. Missing owner fields are a refusal, not a feed fallback.
package struct OrdinaryDirectHistoryInput: Sendable {
    package let userID: String?
    package let directory: String?
    package let rawAuthoredText: String
    package let knownNotices: [OrdinaryStoredHistoryProjection.ExpectedNotice]

    package init(userID: String?, directory: String?, rawAuthoredText: String,
                 knownNotices: [OrdinaryStoredHistoryProjection.ExpectedNotice]) {
        self.userID = userID
        self.directory = directory
        self.rawAuthoredText = rawAuthoredText
        self.knownNotices = knownNotices
    }
}

/// Required for every OpenAI-compatible caller. Ordinary mode can neither
/// omit its owner input nor silently enter the old selected-history pipeline.
package enum DirectOpenAIHistoryAdmission: Sendable {
    case ordinary(OrdinaryDirectHistoryInput)
    case pointContext
    case orchestrator
    case routed

    /// - Input: Captured composer mode and exact ordinary input.
    /// - Output: Required history admission.
    /// - What: Normal can never silently use point or routed history.
    /// - Dependencies: ContextMode.
    package static func composer(mode: ContextMode, input: OrdinaryDirectHistoryInput) -> Self {
        switch mode {
        case .normal: .ordinary(input)
        case .pointContext: .pointContext
        case .orchestrator: .orchestrator
        }
    }

    package var usesOrchestratorAdvice: Bool {
        if case .orchestrator = self { return true }
        return false
    }
}

@MainActor
package struct PreparedOrdinaryDirectHistory {
    package let projection: OrdinaryWireHistory.ProjectedHistory
    package var messages: [DirectChatMessage] { projection.entries.map(\.message) }
    package let binding: OrdinaryWirePresentationBinding
    package let capture: OrdinaryWireTurnCapture
    package let authoredProof: OrdinaryWireAuthoredProof
    package let systemPrompt: String
    package let dialect: OrdinaryWireHistory.Dialect
    package let taskGuidance: TaskGuidanceFinalComposition.Prepared?
    let admittedInput: OrdinaryDirectHistoryInput

    /// - Input: original composer admission and exact installed store/phase owner.
    /// - Output: true only for the same admitted request and still-installed binding.
    /// - What: denial-only check; raw human, directory, row ID and known notices
    ///   compare byte-exactly rather than with Unicode-normalized equality.
    /// - Dependencies: immutable H05 capture and ordinary presentation binding.
    package func matchesCapturedAdmission(_ input: OrdinaryDirectHistoryInput,
                                          store: MessageStore, phases: TurnPhaseCenter) -> Bool {
        guard binding.phases === phases, phases.isActive(binding.turn),
              !phases.isOrdinaryTerminalReserved(binding.turn),
              store.hasOrdinaryWirePresentation(binding),
              let user = input.userID, let admittedUser = admittedInput.userID,
              user.utf8.elementsEqual(admittedUser.utf8),
              let directory = input.directory, let admittedDirectory = admittedInput.directory,
              directory.utf8.elementsEqual(binding.owner.storedDirectory.utf8),
              directory.utf8.elementsEqual(admittedDirectory.utf8),
              input.rawAuthoredText.utf8.elementsEqual(admittedInput.rawAuthoredText.utf8),
              input.knownNotices.count == admittedInput.knownNotices.count else { return false }
        return zip(input.knownNotices, admittedInput.knownNotices).allSatisfy { pair in
            pair.0.rowID.utf8.elementsEqual(pair.1.rowID.utf8)
                && pair.0.content.utf8.elementsEqual(pair.1.content.utf8)
        }
    }

    /// - Input: current dispatch caller's live store.
    /// - Output: throws on any owner, generation or active attempt change.
    /// - What: denial-only check immediately before each physical route attempt.
    /// - Dependencies: bound presentation, exact stored scope.
    package func admitDispatch(store: MessageStore, phases: TurnPhaseCenter) throws {
        guard phases.isActive(binding.turn), !phases.isOrdinaryTerminalReserved(binding.turn),
              store.hasOrdinaryWirePresentation(binding),
              binding.bridge.isOrdinaryWireOwnerCurrent(owner: binding.owner, expectedStorage: binding.storage)
        else { throw CancellationError() }
    }
}

package enum OrdinaryDirectHistoryFailure: LocalizedError, Equatable {
    case missingOwner, unavailableHistory, staleTurn, unresolvedPriorAttempt

    package var errorDescription: String? {
        switch self {
        case .missingOwner: "The ordinary request has no exact saved chat or user row."
        case .unavailableHistory: "The complete ordinary conversation could not be prepared. No model request was sent."
        case .staleTurn: "The ordinary chat changed while preparing this request."
        case .unresolvedPriorAttempt: "An earlier ordinary attempt has not settled. No model request was sent."
        }
    }
}

@MainActor
package enum OrdinaryDirectHistorySendService {
    /// - Input: exact current human row, captured directory, request bytes and live ordinary turn.
    /// - Output: complete chronology and its independently owner-bound capture.
    /// - What: coherent H03 read, H04 projection off MainActor; no fallback to visible tail.
    /// - Dependencies: DatabaseBridge, OrdinaryStoredHistoryProjection, OrdinaryWireTurnCapture.
    package static func prepare(_ input: OrdinaryDirectHistoryInput, turn: TurnPhaseCenter.Turn,
                                modelText: String, directParts: [MessageContentPart], system: String,
                                dialect: OrdinaryWireHistory.Dialect, bridge: DatabaseBridge,
                                store: MessageStore, phases: TurnPhaseCenter,
                                expectedScope: OrdinaryStoredHistoryScope? = nil,
                                diagnostics: StreamDiagnostics.Sink? = nil,
                                resolveGuidance: (@MainActor (OrdinaryStoredHistorySnapshot) throws -> TaskGuidanceFinalComposition.Prepared)? = nil,
                                beforeCheckpoint: (@Sendable (OrdinaryWireHistory.TurnState) async throws -> Void)? = nil
    ) async throws -> PreparedOrdinaryDirectHistory {
        guard let userID = input.userID, !userID.isEmpty, let directory = input.directory,
              let sessionID = turn.sessionID, let assistantID = turn.assistantID, !sessionID.isEmpty,
              (store.dbBridge as? DatabaseBridge) === bridge,
              let generation = bridge.db.startupReadReceipt else { throw OrdinaryDirectHistoryFailure.missingOwner }
        guard phases.isActive(turn), !Task.isCancelled else { throw CancellationError() }
        guard !store.hasUnsettledOrdinaryWirePresentation(sessionID: sessionID) else {
            throw OrdinaryDirectHistoryFailure.unresolvedPriorAttempt
        }
        let scope = try await bridge.prepareOrdinaryHistoryScope(sessionID: sessionID,
            expectedDirectory: directory, expectedGeneration: generation)
        guard phases.isActive(turn), !Task.isCancelled, (store.dbBridge as? DatabaseBridge) === bridge,
              expectedScope.map({ $0.owner == scope.owner && $0.storage == scope.storage }) != false
        else { throw CancellationError() }
        let snapshot = try await bridge.prepareOrdinaryStoredHistoryForSend(owner: scope.owner,
                                                                            expectedStorage: scope.storage)
        // A previous started physical action may have completed after Stop or
        // a failed checkpoint. Unknown is not permission to send again. A
        // terminal but rejected historical row still has its honest raw fallback.
        guard snapshot.includesOrdinaryWireLedger,
              !snapshot.recordedTurns.contains(where: { $0.isCurrent && $0.turn.state == .inFlight }),
              !snapshot.rejectedRecordedTurns.contains(where: { $0.isCurrent && $0.state == .inFlight }) else {
            throw OrdinaryDirectHistoryFailure.unresolvedPriorAttempt
        }
        // Optional final guidance uses this same coherent ordinary snapshot.
        // Resolve before projection or H05 binding; a refusal cannot dispatch.
        let taskGuidance = try resolveGuidance?(snapshot)
        let effectiveSystem = taskGuidance?.instruction.text ?? system
        let current = OrdinaryWireHistory.CurrentUser(sessionID: sessionID, rowID: userID,
            content: .init(modelText, parts: directParts.isEmpty ? nil : directParts.map(Self.ordinaryHistoryPart)))
        let boundary = OrdinaryStoredHistoryProjection.Boundary.persistedCurrentTurn(
            rawAuthoredText: input.rawAuthoredText, assistantID: assistantID,
            assistantPlaceholderBody: "", knownNotices: input.knownNotices)
        let projected = try await Self.projectOrdinaryHistory(snapshot: snapshot, scope: scope, currentUser: current,
                                                              boundary: boundary, system: effectiveSystem, dialect: dialect)
        guard phases.isActive(turn), !Task.isCancelled, (store.dbBridge as? DatabaseBridge) === bridge,
              bridge.isOrdinaryWireOwnerCurrent(owner: scope.owner, expectedStorage: scope.storage),
              let binding = OrdinaryWirePresentationBinding(turn: turn, owner: scope.owner,
                    storage: scope.storage, bridge: bridge, phases: phases),
              store.bindOrdinaryWirePresentation(binding)
        else { throw CancellationError() }
        let capture = makeOrdinaryWireCapture(current: current, binding: binding, phases: phases,
                                              store: store, authoredProof: projected.proof,
                                              diagnostics: diagnostics, beforeCheckpoint: beforeCheckpoint)
        return .init(projection: projected.projection, binding: binding, capture: capture,
                     authoredProof: projected.proof, systemPrompt: effectiveSystem, dialect: dialect,
                     taskGuidance: taskGuidance, admittedInput: input)
    }

    /// - Input: immutable owner-validated snapshot and exact current wire body.
    /// - Output: ordered normal-mode provider input.
    /// - What: performs no history selection, cap, file IO, or provider dispatch.
    /// - Dependencies: H04 and H01 pure adapters.
    private nonisolated static func projectOrdinaryHistory(
        snapshot: OrdinaryStoredHistorySnapshot, scope: OrdinaryStoredHistoryScope,
        currentUser: OrdinaryWireHistory.CurrentUser, boundary: OrdinaryStoredHistoryProjection.Boundary,
        system: String, dialect: OrdinaryWireHistory.Dialect
    ) async throws -> (projection: OrdinaryWireHistory.ProjectedHistory, proof: OrdinaryWireAuthoredProof) {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: scope.owner,
                expectedStorage: scope.storage, currentUser: currentUser, boundary: boundary)
            guard let proof = prepared.currentAuthoredProof else { throw OrdinaryDirectHistoryFailure.unavailableHistory }
            let projection = try OrdinaryWireHistory.projectWithLayout(prepared.prior, currentUser: prepared.currentUser,
                systemPrompt: system, dialect: dialect)
            try Task.checkCancellation()
            return (projection, proof)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    /// - Input: Actual outgoing content part.
    /// - Output: Equivalent typed wire-history part.
    /// - What: Preserve text, attachments, MIME metadata and filenames.
    /// - Dependencies: MessageContentPart and OrdinaryWireHistory.Part.
    private nonisolated static func ordinaryHistoryPart(_ part: MessageContentPart) -> OrdinaryWireHistory.Part {
        switch part {
        case .text(let text): .text(text)
        case .imageURL(let url): .imageURL(url)
        case .file(let mime, let url, let filename): .file(mime: mime, url: url, filename: filename)
        }
    }

    /// - Input: the actual current message and exact admitted UI binding.
    /// - Output: per-attempt checkpoint sink, no generic metadata overwrite.
    /// - What: a new claim requires current active turn; later observed outcomes
    ///   may persist for the same retired turn while the storage CAS still owns it.
    /// - Dependencies: OrdinaryWireTurnCapture, DatabaseBridge conditional ledger.
    private enum CheckpointAdmission: Sendable {
        case active
        case retiredStop
        case terminalLostToStop
        case reserved(TurnPhaseCenter.OrdinaryTerminalReservation)
        case denied
    }

    /// - Input: Current human frame, exact writer/phase binding and immutable authored proof.
    /// - Output: One per-attempt conditional checkpoint capture.
    /// - What: Denial, terminal reservation and same-attempt DB CAS remain distinct.
    /// - Dependencies: OrdinaryWireTurnCapture, DatabaseBridge and TurnPhaseCenter.
    private static func makeOrdinaryWireCapture(current: OrdinaryWireHistory.CurrentUser,
        binding: OrdinaryWirePresentationBinding, phases: TurnPhaseCenter,
        store: MessageStore, authoredProof: OrdinaryWireAuthoredProof,
        diagnostics: StreamDiagnostics.Sink?,
        beforeCheckpoint: (@Sendable (OrdinaryWireHistory.TurnState) async throws -> Void)?) -> OrdinaryWireTurnCapture {
        let turn = binding.turn
        let owner = binding.owner
        let storage = binding.storage
        let bridge = binding.bridge
        let identity = OrdinaryWireHistory.Owner(sessionID: owner.sessionID, userID: current.rowID,
            assistantID: binding.assistantID, attemptID: turn.ordinaryWireAttemptID)
        return .init(owner: identity, currentUser: current, diagnostics: diagnostics) { receipt in
            // Pre-DB linearization for true terminal outcomes. Once reserved,
            // Stop may cancel queued work but cannot cancel this final save.
            // A retired Stop may still save observed results and its own
            // interrupted ledger, never a later completed/failure replacement.
            let admission = await MainActor.run { () -> CheckpointAdmission in
                guard phases.turn(for: turn.sessionID) == turn,
                      store.hasOrdinaryWirePresentation(binding),
                      (receipt.previousRevision != nil || phases.isActive(turn)) else { return .denied }
                if receipt.turn.state == .inFlight {
                    return phases.isOrdinaryTerminalReserved(turn) ? .denied : .active
                }
                if let reservation = phases.reserveOrdinaryTerminal(receipt.turn.state, for: turn) {
                    return .reserved(reservation)
                }
                if phases.phase(for: turn.sessionID) == .cancelled {
                    if receipt.turn.state == .interrupted { return .retiredStop }
                    // This branch executes before any checkpoint hook or SQL
                    // write. The actor may safely finalize the same previous
                    // CAS as interrupted, once, using this exact no-write proof.
                    return .terminalLostToStop
                }
                return .denied
            }
            if case .denied = admission { throw CancellationError() }
            if case .terminalLostToStop = admission {
                throw OrdinaryWireTurnCapture.CaptureError.terminalAdmissionLostToStop
            }
            do {
                // Awaitable instrumentation can coordinate a deterministic
                // test, but cannot replace or authorize the actual SQL write.
                try await beforeCheckpoint?(receipt.turn.state)
                let stillAdmitted = await MainActor.run {
                    guard phases.turn(for: turn.sessionID) == turn,
                          store.hasOrdinaryWirePresentation(binding) else { return false }
                    switch admission {
                    case .active:
                        return receipt.previousRevision != nil || phases.isActive(turn)
                    case .retiredStop:
                        return phases.phase(for: turn.sessionID) == .cancelled
                    case .reserved(let reservation):
                        return phases.ownsOrdinaryTerminalReservation(reservation)
                    case .denied, .terminalLostToStop:
                        return false
                    }
                }
                guard stillAdmitted else { throw CancellationError() }
                try await bridge.checkpointOrdinaryWireHistory(previousRevision: receipt.previousRevision,
                    revision: receipt.revision, turn: receipt.turn, owner: owner, expectedStorage: storage,
                    authoredProof: authoredProof)
                if receipt.turn.state != .inFlight {
                    let terminalAccepted = await MainActor.run {
                        guard phases.turn(for: turn.sessionID) == turn,
                              store.hasOrdinaryWirePresentation(binding) else { return false }
                        switch admission {
                        case .reserved(let reservation):
                            guard phases.acknowledgeOrdinaryTerminal(reservation) else { return false }
                        case .retiredStop:
                            guard phases.phase(for: turn.sessionID) == .cancelled else { return false }
                        default: return false
                        }
                        store.ordinaryWireLedgerDidFinish(binding, state: receipt.turn.state)
                        return phases.turn(for: turn.sessionID) == turn && store.hasOrdinaryWirePresentation(binding)
                    }
                    guard terminalAccepted else { throw CancellationError() }
                }
            } catch {
                if case .reserved(let reservation) = admission {
                    await MainActor.run { phases.releaseOrdinaryTerminal(reservation) }
                }
                throw error
            }
        }
    }
}

/// Shared successor admission: the live writer is local to a MessageStore,
/// but workspace activity and the durable current-attempt header span scenes.
/// It grants no provider/tool permission; it only denies an unsafe successor.
@MainActor
package enum OrdinarySuccessorAdmission {
    package enum Hold: Error, Equatable { case settling, unresolved }

    /// - Input: Exact target session/directory and this scene's storage and phase bindings.
    /// - Output: A saved scope, nil for a truly unsaved chat, or explicit hold.
    /// - What: Verify shared ownership and one indexed ledger header before consuming a new request.
    /// - Dependencies: WorkspaceChatActivity, MessageStore, DatabaseBridge.
    package static func capture(sessionID: String?, directory: String?, bridge: DatabaseBridge,
                                store: MessageStore, phases: TurnPhaseCenter,
                                activity: WorkspaceChatActivity) throws -> OrdinaryStoredHistoryScope? {
        guard let sessionID, !sessionID.isEmpty else { return nil }
        guard !store.hasUnsettledOrdinaryWirePresentation(sessionID: sessionID),
              !activity.isBusy(sessionID, outside: phases) else { throw Hold.settling }
        guard let directory, let generation = bridge.db.startupReadReceipt,
              (store.dbBridge as? DatabaseBridge) === bridge else { throw Hold.unresolved }
        let scope = try bridge.db.readOrdinaryHistoryScope(sessionID: sessionID,
            expectedDirectory: directory, expectedGeneration: generation)
        try recheck(scope, sessionID: sessionID, bridge: bridge, store: store, phases: phases, activity: activity)
        return scope
    }

    /// - Input: Exact settled saved chat, resolved route and selected context mode.
    /// - Output: Same saved owner after any required namespace preparation.
    /// - What: Finish route-specific project preflight before capturing the outgoing schema cookie;
    ///   never substitute a selected workspace or ambient fallback directory.
    /// - Dependencies: DatabaseManager's checked namespace and memory preflights.
    package static func prepareProjectScope(_ scope: OrdinaryStoredHistoryScope, route: SendRoute,
                                           mode: ContextMode, database: DatabaseManager)
        throws -> OrdinaryStoredHistoryScope {
        guard scope.owner.storedDirectory.hasPrefix("/") else { return scope }
        if case .openAICompatible = route {
            return try database.prepareDirectProjectNamespace(before: scope)
        }
        // Serve also opens the project undo/snapshot namespace after its first response.
        // Prepare its exact registered owner before pinning that schema for the whole turn.
        if route == .mimoServe,
           !scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) {
            return try database.prepareDirectProjectNamespace(before: scope)
        }
        if ContextModeLogic.collectsPointContext(mode) {
            return try database.prepareDirectProjectMemory(before: scope)
        }
        return scope
    }

    /// - Input: Exact captured scope, current target and scene bindings.
    /// - Output: Throws for a live old writer, unknown current result or changed owner/storage.
    /// - What: Must be called before new ordinary claim, or before nonordinary physical dispatch.
    /// - Dependencies: DatabaseBridge.hasUnsettledOrdinaryWireAttempt.
    package static func recheck(_ scope: OrdinaryStoredHistoryScope?, sessionID: String?, bridge: DatabaseBridge,
                                store: MessageStore, phases: TurnPhaseCenter, activity: WorkspaceChatActivity) throws {
        guard let sessionID, !sessionID.isEmpty else {
            if scope != nil { throw Hold.unresolved }
            return
        }
        guard !store.hasUnsettledOrdinaryWirePresentation(sessionID: sessionID),
              !activity.isBusy(sessionID, outside: phases) else { throw Hold.settling }
        guard let scope, scope.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
              (store.dbBridge as? DatabaseBridge) === bridge,
              try !bridge.hasUnsettledOrdinaryWireAttempt(owner: scope.owner, expectedStorage: scope.storage)
        else { throw Hold.unresolved }
    }
}
