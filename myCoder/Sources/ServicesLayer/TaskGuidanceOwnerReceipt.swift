import Foundation
import CryptoKit
import MyCoderCore
import MyCoderStorage

/// Inactive G-A1 owner receipt. A matching observation is guidance provenance
/// only: the existing UI admission, storage writer, phase and route gates still
/// decide whether any operation can execute.
package enum TaskGuidanceOwnerReceipt {
    package enum Origin: Sendable, Equatable {
        case human, queuedHuman, retry, automaticAssessment, toolContinuation
    }

    /// Content-free route identity. Unlike SendRoute, it never retains a key.
    package struct RouteIdentity: Sendable, Equatable {
        package enum Kind: Sendable, Equatable { case direct, serve, acp }
        package let kind: Kind
        package let provider: Data
        package let model: Data
        package let endpointSHA256: String?

        /// - Input: exact host-captured transport and provider/model IDs.
        /// - Output: content-free verified shape, or nil for no/inconsistent route.
        /// - What: compare exact UTF-8 identity, never retain credentials.
        /// - Dependencies: SendRoute, SHA256.
        package init?(route: SendRoute, providerID: String, modelID: String) {
            guard !providerID.isEmpty, !modelID.isEmpty,
                  !providerID.utf8.contains(0), !modelID.utf8.contains(0) else { return nil }
            let modelBytes = Data(modelID.utf8)
            provider = Data(providerID.utf8)
            model = modelBytes
            switch route {
            case .openAICompatible(let endpoint, _, let routedModel):
                guard !endpoint.isEmpty, !endpoint.utf8.contains(0),
                      Data(routedModel.utf8) == modelBytes else { return nil }
                kind = .direct
                endpointSHA256 = TaskGuidanceOwnerReceipt.digest(endpoint)
            case .mimoServe:
                kind = .serve
                endpointSHA256 = nil
            case .acp:
                kind = .acp
                endpointSHA256 = nil
            case .none: return nil
            }
        }
    }

    /// R8's exact task owner plus independent backend/Storage observations.
    /// Host must construct this from the actual selected persisted chat before
    /// suspending; a fresh unregistered draft has no such receipt yet. The
    /// initial exact adapter deliberately refuses project/directory aliases.
    package struct Scope: Sendable, Equatable {
        package let owner: TaskGuidanceProfileSelection.ContinuationOwner
        package let backendProjectEpoch: UUID
        package let backendChatEpoch: UInt64
        package let bridge: ObjectIdentifier
        package let storedOwner: OrdinaryStoredHistoryOwner
        package let storage: LocalCommandStorageStamp
        package let contextMode: ContextMode
        package let agentMode: AgentMode
        package let route: RouteIdentity
        package let stage: TaskGuidanceStageContext
        package let verifiedStack: Data?
        package let stackEvidence: ProjectStackMetadataEvidence?
        package var verifiedStackLabel: String? { verifiedStack.flatMap { String(data: $0, encoding: .utf8) } }

        /// - Input: existing R8 owner, actual backend/storage stamps, captured host settings.
        /// - Output: immutable guidance scope, never permission to act or select a chat.
        /// - What: keep backend ABA and raw registered owner separate from visual selection.
        /// - Dependencies: existing exact Storage owner and captured route types.
        package init?(owner: TaskGuidanceProfileSelection.ContinuationOwner,
                      backendProjectEpoch: UUID, backendChatEpoch: UInt64,
                      bridge: ObjectIdentifier, storedOwner: OrdinaryStoredHistoryOwner,
                      storage: LocalCommandStorageStamp, contextMode: ContextMode,
                      agentMode: AgentMode, route: RouteIdentity,
                      stage: TaskGuidanceStageContext, verifiedStack: String?,
                      stackEvidence: ProjectStackMetadataEvidence? = nil) {
            let standalone = storedOwner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
            guard !owner.sessionID.isEmpty, !owner.sessionID.contains(0),
                  owner.sessionID == Data(storedOwner.sessionID.utf8),
                  !storedOwner.storedProjectID.isEmpty,
                  !storedOwner.storedProjectID.utf8.contains(0),
                  !storedOwner.storedDirectory.utf8.contains(0),
                  owner.projectRoot.map({ !$0.isEmpty && !$0.contains(0) }) != false,
                  (owner.projectRoot == nil) == standalone,
                  standalone || owner.projectRoot == Data(storedOwner.storedDirectory.utf8),
                  !standalone || storedOwner.storedDirectory.isEmpty
                      || storedOwner.storedDirectory.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
            else { return nil }
            if let verifiedStack {
                guard (1...64).contains(verifiedStack.utf8.count),
                      verifiedStack.utf8.elementsEqual(verifiedStack.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                      !verifiedStack.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else { return nil }
            }
            if let stackEvidence {
                guard let verifiedStack, stackEvidence.matchesRegisteredOwner(storedOwner,
                    storage: storage, root: owner.projectRoot),
                      verifiedStack.utf8.elementsEqual(stackEvidence.verifiedStack.utf8) else { return nil }
            }
            self.stackEvidence = stackEvidence
            self.owner = owner
            self.backendProjectEpoch = backendProjectEpoch
            self.backendChatEpoch = backendChatEpoch
            self.bridge = bridge
            self.storedOwner = storedOwner
            self.storage = storage
            self.contextMode = contextMode
            self.agentMode = agentMode
            self.route = route
            self.stage = stage
            self.verifiedStack = verifiedStack.map { Data($0.utf8) }
        }
    }

    package struct Human: Sendable, Equatable {
        package let rowID: Data
        package let promptSHA256: String
        package let origin: Origin

        fileprivate init(rowID: String, prompt: String, origin: Origin) {
            self.rowID = Data(rowID.utf8)
            self.promptSHA256 = TaskGuidanceOwnerReceipt.digest(prompt)
            self.origin = origin
        }
    }

    package struct Pending: Sendable, Equatable {
        package let scope: Scope
        package let human: Human

        /// - Input: freshly re-observed current scope and original preassigned human row/text.
        /// - Output: whether the pre-admission observation remains exact.
        /// - What: reject changed capture before appending a row or creating a turn nonce.
        /// - Dependencies: bytewise request digest, R8 owner and backend/storage stamps.
        package func matchesBeforeAdmission(scope current: Scope, userID: String, prompt: String) -> Bool {
            scope == current && human.rowID == Data(userID.utf8)
                && human.promptSHA256 == TaskGuidanceOwnerReceipt.digest(prompt)
        }
    }

    /// Observed authored row after its actual persistence, before an assistant
    /// nonce/shell or actual model send. It never contains permission or raw text.
    package struct AuthoredObservation: Sendable, Equatable {
        package let pending: Pending
        fileprivate let row: AuthoredRowIdentity

        fileprivate init(pending: Pending, row: AuthoredRowIdentity) {
            self.pending = pending
            self.row = row
        }
        /// - Input: exactly retained original human prompt after the actual capture.
        /// - Output: original persisted human row and display part witness, never a new human capture.
        /// - What: a later delegated child write cannot borrow a recreated parent session or replacement human row.
        /// - Dependencies: this authored observation and the original request digest.
        package func guidedChildParentHuman(_ prompt: String) -> CapturedGuidedParentHumanWitness? {
            guard let user = String(data: pending.human.rowID, encoding: .utf8),
                  let part = row.textPartID.flatMap({ String(data: $0, encoding: .utf8) }),
                  pending.matchesBeforeAdmission(scope: pending.scope, userID: user, prompt: prompt)
            else { return nil }
            return .init(owner: pending.scope.storedOwner, storage: pending.scope.storage, userID: user,
                rowID: row.row.rowID, createdAtSeconds: row.row.createdAtSeconds,
                displayPartID: part, rawPrompt: prompt, allowsCompiledContext: pending.scope.contextMode != .normal)
        }
        /// - Input: separately verified post-compiler point/orchestrator observation.
        /// - Output: true only for the original pre-compiler human incarnation and display part.
        /// - What: keep ordinary H05's raw-only binder unchanged.
        /// - Dependencies: exact bounded Storage suffix receipt.
        package func matchesPointStored(_ observation: TaskGuidancePointStoredObservation) -> Bool {
            pending.scope.contextMode != .normal && observation.owner == pending.scope.storedOwner
                && observation.storage == pending.scope.storage
                && row.row == .init(rowID: observation.humanRowID, createdAtSeconds: observation.humanCreated)
                && row.textPartID == observation.humanTextPartID
        }
    }

    package struct Bound: Sendable, Equatable {
        package let pending: Pending
        private let humanRow: AuthoredRowIdentity
        private let assistantRow: RowIdentity
        package let attemptID: UUID
        package let assistantID: Data

        fileprivate init(pending: Pending, row: AuthoredRowIdentity, assistantRow: RowIdentity,
                         turn: TurnPhaseCenter.Turn, assistantID: String) {
            self.pending = pending
            humanRow = row
            self.assistantRow = assistantRow
            attemptID = turn.ordinaryWireAttemptID
            self.assistantID = Data(assistantID.utf8)
        }

        /// - Input: retained owner of this live attempt, its actual phases and fresh owner-scoped SQL snapshot.
        /// - Output: whether the old receipt still identifies the exact request and live attempt.
        /// - What: do not recapture a different visible scene; the host must supply the retained admitted scope.
        /// - Dependencies: TurnPhaseCenter.isActive, exact stored authored row.
        @MainActor package func matchesRetained(scope current: Scope, snapshot: OrdinaryStoredHistorySnapshot,
                                               turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) -> Bool {
            guard pending.scope == current,
                  phases.isActive(turn), turn.ordinaryWireAttemptID == attemptID,
                  turn.sessionID.map({ Data($0.utf8) }) == current.owner.sessionID,
                  turn.assistantID.map({ Data($0.utf8) }) == assistantID,
                  let row = TaskGuidanceOwnerReceipt.latestOwnedHuman(pending, snapshot: snapshot),
                  let assistant = snapshot.entries.first(where: {
                      $0.record.role == "assistant" && Data($0.record.id.utf8) == assistantID
                  }),
                  Data(assistant.record.sessionId.utf8) == current.owner.sessionID,
                  !MessageMetadataCodec.decode(assistant.record.metadata).wasInterrupted
            else { return false }
            return row == humanRow && RowIdentity(entry: assistant) == assistantRow
        }

        /// - Input: current owner-scoped snapshot, exact completed turn and phase center.
        /// - Output: exact persisted human/answer pair or nil.
        /// - What: a prepared shell, stale attempt or interrupted answer cannot be reviewed.
        /// - Dependencies: current completed ordinary wire ledger and immutable bound row identities.
        @MainActor package func completedRows(snapshot: OrdinaryStoredHistorySnapshot,
                                                turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter)
            -> (human: OrdinaryStoredHistoryEntry, answer: OrdinaryStoredHistoryEntry)? {
            let scope = pending.scope
            guard !Task.isCancelled, snapshot.includesOrdinaryWireLedger,
                  phases.turn(for: turn.sessionID) == turn, phases.phase(for: turn.sessionID) == .finished,
                  turn.ordinaryWireAttemptID == attemptID,
                  turn.sessionID.map({ Data($0.utf8) }) == scope.owner.sessionID,
                  turn.assistantID.map({ Data($0.utf8) }) == assistantID,
                  let human = TaskGuidanceOwnerReceipt.latestOwnedHuman(pending, snapshot: snapshot), human == humanRow,
                  let user = snapshot.entries.last(where: { $0.record.role == "user" }),
                  let answer = snapshot.entries.last(where: { $0.record.role == "user" || $0.record.role == "assistant" }),
                  answer.record.role == "assistant", Data(answer.record.id.utf8) == assistantID,
                  Data(answer.record.sessionId.utf8) == scope.owner.sessionID,
                  RowIdentity(entry: answer) == assistantRow, answer.record.isFinished,
                  !MessageMetadataCodec.decode(answer.record.metadata).wasInterrupted,
                  snapshot.recordedTurns.contains(where: {
                      $0.isCurrent && $0.turn.state == .completed && $0.bodyRevision >= 0
                          && $0.turn.owner.attemptID == attemptID && $0.userRowID == user.rowID
                          && $0.assistantRowID == answer.rowID
                          && Data($0.turn.owner.sessionID.utf8) == scope.owner.sessionID
                          && Data($0.turn.owner.userID.utf8) == pending.human.rowID
                          && Data($0.turn.owner.assistantID.utf8) == assistantID
                  }) else { return nil }
            return (user, answer)
        }

        /// - Input: a plan rendered from the currently retained original human request.
        /// - Output: exact local task/owner/prompt/mode/stage match only.
        /// - What: never give a retry or quality callback a new selected human identity.
        /// - Dependencies: TaskGuidanceCardPlan's local receipt.
        package func identifies(_ plan: TaskGuidanceCardPlan.Plan) -> Bool {
            let receipt = plan.receipt
            let stack = (receipt.recommendation.catalogHint?.verifiedStack).map { Data($0.utf8) }
            let expectedStack: Data?
            switch receipt.recommendation.recommendedProfile {
            case .conversation, .brainstorm, .research, .deepResearch: expectedStack = nil
            case .projectArchitecture, .atomicTaskPlanning, .implementation, .repair, .testing, .codeReview:
                expectedStack = pending.scope.verifiedStack
            }
            return stack == expectedStack && receipt.taskOwner == pending.scope.owner
                && receipt.currentRequestSHA256 == pending.human.promptSHA256
                && receipt.mode == pending.scope.agentMode
                && receipt.stageContext == pending.scope.stage
        }

        /// - Input: nonhuman follow-on with the original retained human row/text.
        /// - Output: the unchanged human identity or nil; no new pending capture or nonce.
        /// - What: distinguish retry/assessment/tool continuation from a new human request.
        /// - Dependencies: exact pending human row/prompt.
        package func originalForFollowOn(origin: Origin, userID: String, prompt: String) -> Human? {
            guard origin != .human, origin != .queuedHuman,
                  pending.human.rowID == Data(userID.utf8),
                  pending.human.promptSHA256 == TaskGuidanceOwnerReceipt.digest(prompt) else { return nil }
            return pending.human
        }
    }

    /// Existing persisted SQLite row locator, not a new durable incarnation.
    /// A host must bind stronger authored/attachment proof at active integration.
    fileprivate struct RowIdentity: Sendable, Equatable {
        let rowID: Int64
        let createdAtSeconds: Int64

        init(entry: OrdinaryStoredHistoryEntry) {
            self.init(rowID: entry.rowID, createdAtSeconds: entry.createdAtSeconds)
        }

        init(rowID: Int64, createdAtSeconds: Int64) {
            self.rowID = rowID
            self.createdAtSeconds = createdAtSeconds
        }
    }

    /// Exact observed textual display identifier is retained across provisional
    /// and bound states. A differently saved part cannot silently replace it.
    fileprivate struct AuthoredRowIdentity: Sendable, Equatable {
        let row: RowIdentity
        let textPartID: Data?
    }

    /// - Input: preassigned actual textual human row ID, text and already captured exact scope.
    /// - Output: pending receipt only for human/queued human provenance.
    /// - What: no IO, no phase admission, no nonce; attachments-only requests need a separate host proof.
    /// - Dependencies: R8 owner and exact SHA256.
    package static func capture(scope: Scope, origin: Origin, userID: String, prompt: String) -> Pending? {
        guard origin == .human || origin == .queuedHuman, !userID.isEmpty,
              !userID.utf8.contains(0), !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return .init(scope: scope, human: .init(rowID: userID, prompt: prompt, origin: origin))
    }

    /// - Input: unchanged pending capture and actual scoped raw read after its user append.
    /// - Output: provisional exact authored row, no assistant or attempt nonce.
    /// - What: prove this newest human row before compiling guidance; do not infer one from a planner or preview.
    /// - Dependencies: coherent Storage snapshot and original human digest.
    package static func observePersistedHuman(_ pending: Pending, scope current: Scope,
                                              snapshot: OrdinaryStoredHistorySnapshot) -> AuthoredObservation? {
        guard pending.scope == current, let last = snapshot.entries.last,
              last.record.role == "user",
              let human = latestOwnedHuman(pending, snapshot: snapshot),
              human.row == RowIdentity(entry: last) else { return nil }
        return .init(pending: pending, row: human)
    }

    /// - Input: same pending capture, actual scoped latest-human Storage observation.
    /// - Output: the same provisional authored receipt as a compatible full snapshot, or nil.
    /// - What: use the bounded one-human read, never manufacture a full-history snapshot,
    ///   a turn nonce, permission or a new human identity. The host rechecks freshness.
    /// - Dependencies: TaskGuidanceStoredHumanObservation, exact prompt digest and display part.
    package static func observePersistedHuman(_ pending: Pending, scope current: Scope,
                                              observation: TaskGuidanceStoredHumanObservation) -> AuthoredObservation? {
        let record = observation.record
        guard pending.scope == current,
              observation.owner == current.storedOwner, observation.storage == current.storage,
              observation.rowID > 0, record.role == "user",
              Data(record.sessionId.utf8) == current.owner.sessionID,
              Data(record.id.utf8) == pending.human.rowID,
              digest(record.content) == pending.human.promptSHA256,
              record.reasoning == nil, record.modelId == nil, record.providerId == nil,
              record.promptTokens == nil, record.completionTokens == nil, record.costUsd == nil,
              !MessageMetadataCodec.decode(record.metadata).wasInterrupted,
              exactTextDisplay(record: record, parts: observation.parts, allowEmpty: false),
              let part = observation.parts.first else { return nil }
        let identity = AuthoredRowIdentity(row: .init(rowID: observation.rowID,
            createdAtSeconds: observation.createdAtSeconds), textPartID: Data(part.id.utf8))
        return .init(pending: pending, row: identity)
    }

    /// - Input: unchanged provisional authored row, actual stored human/shell and already-admitted host turn.
    /// - Output: bound local guidance receipt, never a newly created turn or permission.
    /// - What: only existing phase admission and exact latest human raw text/row can bind this observation.
    /// - Dependencies: coherent owner-scoped snapshot, TurnPhaseCenter.
    @MainActor package static func bind(_ authored: AuthoredObservation, scope current: Scope,
                                        snapshot: OrdinaryStoredHistorySnapshot,
                                        turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) -> Bound? {
        let pending = authored.pending
        guard pending.scope == current, phases.isActive(turn),
              turn.sessionID.map({ Data($0.utf8) }) == current.owner.sessionID,
              let assistantID = turn.assistantID, !assistantID.isEmpty,
              let last = snapshot.entries.last, last.record.role == "assistant",
              Data(last.record.id.utf8) == Data(assistantID.utf8),
              Data(last.record.sessionId.utf8) == current.owner.sessionID, !last.record.isFinished,
              last.record.content.isEmpty, last.record.reasoning?.isEmpty != false, last.parts.isEmpty,
              last.record.promptTokens == nil, last.record.completionTokens == nil, last.record.costUsd == nil,
              !MessageMetadataCodec.decode(last.record.metadata).wasInterrupted,
              let human = latestOwnedHuman(pending, snapshot: snapshot), human == authored.row,
              let humanIndex = snapshot.entries.lastIndex(where: { $0.rowID == human.row.rowID }),
              humanIndex + 2 == snapshot.entries.count
        else { return nil }
        return .init(pending: pending, row: human, assistantRow: .init(entry: last),
                     turn: turn, assistantID: assistantID)
    }

    /// - Input: exact pending receipt and coherent scoped historical read supplied by Storage.
    /// - Output: identity of its actual latest human row, or nil on any owner/text mismatch.
    /// - What: never borrow a prior user turn or a rendered assistant/tool response.
    /// - Dependencies: OrdinaryStoredHistorySnapshot raw entries.
    private static func latestOwnedHuman(_ pending: Pending, snapshot: OrdinaryStoredHistorySnapshot) -> AuthoredRowIdentity? {
        guard snapshot.owner == pending.scope.storedOwner,
              snapshot.storage == pending.scope.storage,
              let row = snapshot.entries.last(where: { $0.record.role == "user" }),
              row.record.reasoning?.isEmpty != false,
              exactTextDisplay(record: row.record, parts: row.parts, allowEmpty: true),
              row.record.promptTokens == nil, row.record.completionTokens == nil, row.record.costUsd == nil,
              !MessageMetadataCodec.decode(row.record.metadata).wasInterrupted,
              Data(row.record.sessionId.utf8) == pending.scope.owner.sessionID,
              Data(row.record.id.utf8) == pending.human.rowID,
              digest(row.record.content) == pending.human.promptSHA256
        else { return nil }
        return .init(row: .init(entry: row), textPartID: row.parts.first.map { Data($0.id.utf8) })
    }

    /// - Input: raw authored row, its persisted display parts and legacy empty-part allowance.
    /// - Output: optional legacy empty part or the exact duplicate text display, never unknown material.
    /// - What: genuine early user rows may have isFinished=false; that UI flag is not
    ///   authorship. The actual bounded reader requires the one text-only builder part.
    /// - Dependencies: MessagePartsBuilder, DatabaseBridge part representation.
    private static func exactTextDisplay(record: MessageRecord, parts: [MessagePartRecord],
                                         allowEmpty: Bool) -> Bool {
        if parts.isEmpty { return allowEmpty }
        guard parts.count == 1, let part = parts.first,
              part.messageId.utf8.elementsEqual(record.id.utf8),
              part.type == "text", part.sequenceOrder == 0, let text = part.content,
              text.utf8.elementsEqual(record.content.utf8),
              part.toolName == nil, part.toolArgs == nil, part.toolResult == nil, part.toolCallId == nil
        else { return false }
        return true
    }

    /// - Input: exact UTF-8 text, unmodified.
    /// - Output: stable lowercase SHA-256, never raw body in the receipt.
    /// - What: distinguish Unicode-equivalent but byte-different source.
    /// - Dependencies: CryptoKit.
    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
