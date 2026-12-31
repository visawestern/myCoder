import Foundation
import MyCoderCore
import MyCoderStorage

/// Inactive, process-local evidence policy for one genuine Orchestrator
/// request. It neither grants tools nor writes history nor starts a turn.
/// The host must still prove queue/admission ownership, physically attest
/// the same saved human, and apply its live tool, phase and route fences.
@MainActor
package final class OrchestratorHumanIntake {
    package enum Destination: Equatable {
        case immediate(reservation: UUID)
        case queued(itemID: UUID)
    }

    package enum ClaimSource: Equatable {
        case immediate(reservation: UUID)
        case queued(MessageQueue.ProcessingClaim)
    }

    package enum AppendOutcome {
        case immediateCommitted
        case immediateNotCommitted
        case queued(QueuedUserAppendOutcome)
    }

    /// Epochs belong to actual host-owned mutations. Equality of a value that
    /// has changed and changed back isn't a substitute for these observations.
    package struct OwnerState: Equatable, Sendable {
        package let scope: TaskGuidanceOwnerReceipt.Scope
        package let registry: CapturedRoutedProjectRegistryWitness
        package let modeEpoch: UUID
        package let routesEpoch: UUID

        package init(scope: TaskGuidanceOwnerReceipt.Scope, registry: CapturedRoutedProjectRegistryWitness,
                     modeEpoch: UUID, routesEpoch: UUID) {
            self.scope = scope
            self.registry = registry
            self.modeEpoch = modeEpoch
            self.routesEpoch = routesEpoch
        }
    }

    package struct Claim: Equatable {
        fileprivate let intakeID: UUID
        fileprivate let nonce: UUID
        fileprivate let source: ClaimSource
    }

    /// The one actual original physical human, not a current attempt or
    /// reusable permission. Only a successful append can construct this.
    package struct BoundHuman: Sendable {
        fileprivate let intakeID: UUID
        package let authored: TaskGuidanceOwnerReceipt.AuthoredObservation
        package let witness: CapturedGuidedParentHumanWitness
        package let prompt: String
        package let logicalMessageID: String
    }

    /// A copyable value identifying a particular live attempt. Its containing
    /// intake cell is one-use; a copied old attempt cannot authorize a retry.
    package struct Attempt: Equatable, Sendable {
        fileprivate let intakeID: UUID
        fileprivate let phaseOwner: ObjectIdentifier
        package let turn: TurnPhaseCenter.Turn
    }

    private enum State {
        case waiting
        case claimed(Claim)
        case bound(BoundHuman)
        case active(BoundHuman, Attempt)
        case handingOff(BoundHuman, UUID)
        case retired
    }

    private let id = UUID()
    private let originOwner: OwnerState
    private let destination: Destination
    private let pending: TaskGuidanceOwnerReceipt.Pending
    private let prompt: String
    private let logicalMessageID: String
    private var state: State = .waiting
    private var releasedQueueNonces: Set<UUID> = []

    /// - Input: actual originating host capture, raw human bytes, saved project and one destination.
    /// - Output: one inert intake cell, or nil for nonhuman, nonexecution or unverified owner.
    /// - What: reuse the original human receipt instead of deriving one from a role or model output.
    /// - Dependencies: TaskGuidanceOwnerReceipt, exact registry, deterministic human profile.
    package init?(owner: OwnerState, origin: TaskGuidanceOwnerReceipt.Origin, userID: String,
                  rawPrompt: String, logicalMessageID: String, destination: Destination) {
        let scope = owner.scope
        let root = scope.storedOwner.storedDirectory
        guard !Task.isCancelled,
              scope.contextMode == .orchestrator, scope.agentMode == .build, scope.route.kind != .acp,
              root.hasPrefix("/"), root != "/", scope.storedOwner.storedProjectID.utf8.elementsEqual(root.utf8),
              scope.owner.projectRoot == Data(root.utf8),
              owner.registry.owner == scope.storedOwner, owner.registry.storage == scope.storage,
              !rawPrompt.hasPrefix("/"), rawPrompt.utf8.count <= 65_536, !rawPrompt.utf8.contains(0),
              Self.validIdentifier(logicalMessageID), Self.validIdentifier(userID)
        else { return nil }
        switch (origin, destination) {
        case (.human, .immediate), (.queuedHuman, .queued): break
        default: return nil
        }
        let profile = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: rawPrompt, mode: scope.agentMode,
            isSoftwareProject: scope.verifiedStackLabel != nil, verifiedStack: scope.verifiedStackLabel)
        guard profile.recommendedProfile.isExecutionOriented,
              let pending = TaskGuidanceOwnerReceipt.capture(scope: scope, origin: origin, userID: userID, prompt: rawPrompt)
        else { return nil }
        originOwner = owner
        self.destination = destination
        self.pending = pending
        prompt = rawPrompt
        self.logicalMessageID = logicalMessageID
    }

    /// - Input: live exact reservation or actual queue claim, same owner and preassigned human payload.
    /// - Output: one claim only while the original intake is waiting.
    /// - What: a foreign or duplicate callback cannot consume a legitimate active claim.
    /// - Dependencies: TaskGuidanceOwnerReceipt.Pending and actual host claim identity.
    package func claim(_ source: ClaimSource, owner: OwnerState, userID: String, rawPrompt: String) -> Claim? {
        guard case .waiting = state, matchesDestination(source) else { return nil }
        if case .queued(let queueClaim) = source, releasedQueueNonces.contains(queueClaim.nonce) { return nil }
        guard ownerCurrent(owner),
              pending.matchesBeforeAdmission(scope: owner.scope, userID: userID, prompt: rawPrompt) else {
            retire()
            return nil
        }
        let claim = Claim(intakeID: id, nonce: UUID(), source: source)
        state = .claimed(claim)
        return claim
    }

    /// - Input: exact claimed append result, real persisted human observation and fresh owner/human predicates.
    /// - Output: one bound original human only after commit and, for queue, acknowledgement.
    /// - What: uncommitted exact queue claim can be released; a committed but unacknowledged row is terminal.
    /// - Dependencies: existing queued append outcome and TaskGuidanceOwnerReceipt.
    package func complete(_ claim: Claim, outcome: AppendOutcome, owner: OwnerState,
                          observation: TaskGuidanceStoredHumanObservation?,
                          humanCurrent: (CapturedGuidedParentHumanWitness) -> Bool) -> BoundHuman? {
        guard case .claimed(let actual) = state, claim == actual, claim.intakeID == id else { return nil }
        guard ownerCurrent(owner) else {
            retire()
            return nil
        }
        switch (destination, outcome) {
        case (.immediate, .immediateCommitted), (.queued, .queued(.committedAndAcknowledged)): break
        case (.queued, .queued(.notCommitted)):
            // This specific claim did not append any row. A later actual
            // claim for the same retained item may try, never this old nonce.
            guard case .queued(let queueClaim) = claim.source else {
                retire()
                return nil
            }
            releasedQueueNonces.insert(queueClaim.nonce)
            state = .waiting
            return nil
        default:
            retire()
            return nil
        }
        guard let observation,
              let authored = TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: owner.scope,
                  observation: observation),
              let witness = authored.guidedChildParentHuman(prompt) else {
                  retire()
                  return nil
              }
        let current = humanCurrent(witness)
        guard case .claimed(let retained) = state, retained == actual else { return nil }
        guard current, !Task.isCancelled else {
            retire()
            return nil
        }
        let bound = BoundHuman(intakeID: id, authored: authored, witness: witness,
            prompt: prompt, logicalMessageID: logicalMessageID)
        state = .bound(bound)
        return bound
    }

    /// - Input: the already bound original human, actual active host attempt and current owner evidence.
    /// - Output: exactly one initial phase-bound value, never a new attempt or tool permission.
    /// - What: revalidate the actual human independently of a retained observation.
    /// - Dependencies: TurnPhaseCenter, registered owner and existing human witness.
    package func bindFirstAttempt(_ bound: BoundHuman, owner: OwnerState, turn: TurnPhaseCenter.Turn,
        phases: TurnPhaseCenter, humanCurrent: (CapturedGuidedParentHumanWitness) -> Bool) -> Attempt? {
        guard case .bound(let retained) = state, sameBound(bound, retained) else { return nil }
        guard ownerCurrent(owner), turnCurrent(turn, phases: phases) else {
            retire()
            return nil
        }
        let current = humanCurrent(retained.witness)
        guard case .bound(let stillBound) = state, sameBound(retained, stillBound) else { return nil }
        guard current, !Task.isCancelled, turnCurrent(turn, phases: phases) else {
            retire()
            return nil
        }
        let attempt = Attempt(intakeID: id, phaseOwner: ObjectIdentifier(phases), turn: turn)
        state = .active(retained, attempt)
        return attempt
    }

    /// - Input: exact current attempt, fresh registered owner and actual human witness recheck.
    /// - Output: live evidence only; a stale handle does not retire its valid successor.
    /// - What: cancellation, newer user, changed owner/mode/routes retire this original capability permanently.
    /// - Dependencies: actual phase and host storage/route checks.
    package func isCurrent(_ attempt: Attempt, owner: OwnerState, phases: TurnPhaseCenter,
                           humanCurrent: (CapturedGuidedParentHumanWitness) -> Bool) -> Bool {
        guard case .active(let bound, let retained) = state, attempt == retained else { return false }
        guard ownerCurrent(owner), attempt.phaseOwner == ObjectIdentifier(phases),
              turnCurrent(attempt.turn, phases: phases) else {
                  retire()
                  return false
              }
        let current = humanCurrent(bound.witness)
        guard case .active(_, let stillActive) = state, retained == stillActive else { return false }
        guard current, !Task.isCancelled, turnCurrent(attempt.turn, phases: phases) else {
            retire()
            return false
        }
        return true
    }

    /// - Input: exact currently active, retrying Serve attempt and original logical message.
    /// - Output: a fresh attempt only through an existing synchronous host continuation.
    /// - What: retire the old handle before allowing the host to continue, then require the same
    ///   original assistant/session, a new nonce and fresh owner/human evidence. No generic rebind;
    ///   typed routed correction authority must be a separately verified host path.
    /// - Dependencies: existing LegacyServeRetryOwner admission at the caller, TurnPhaseCenter.
    package func rebindServeBusy(_ previous: Attempt, logicalMessageID: String, phases: TurnPhaseCenter,
        revalidateOwner: () -> OwnerState?, humanCurrent: (CapturedGuidedParentHumanWitness) -> Bool,
        continueExistingTurn: (TurnPhaseCenter.Turn) -> TurnPhaseCenter.Turn?) -> Attempt? {
        guard case .active(let bound, let actual) = state, previous == actual else { return nil }
        guard pending.scope.route.kind == .serve,
              self.logicalMessageID.utf8.elementsEqual(logicalMessageID.utf8),
              let initialOwner = revalidateOwner(),
              isCurrent(previous, owner: initialOwner, phases: phases, humanCurrent: humanCurrent),
              case .retrying = phases.phase(for: previous.turn.sessionID)
        else {
            retire()
            return nil
        }
        let handoffID = UUID()
        state = .handingOff(bound, handoffID)
        // No await occurs between the old active validation and existing
        // continuation. Reentrant retirement must still win after callbacks.
        guard let turn = continueExistingTurn(previous.turn),
              case .handingOff(let saved, let token) = state, token == handoffID, sameBound(saved, bound),
              turn.ordinaryWireAttemptID != previous.turn.ordinaryWireAttemptID,
              turn.assistantID.map({ Data($0.utf8) }) == previous.turn.assistantID.map({ Data($0.utf8) }),
              !phases.isActive(previous.turn), turnCurrent(turn, phases: phases),
              let currentOwner = revalidateOwner(), ownerCurrent(currentOwner),
              humanCurrent(bound.witness), !Task.isCancelled,
              case .handingOff(_, let stillHandingOff) = state, stillHandingOff == handoffID
        else {
            retire()
            return nil
        }
        let next = Attempt(intakeID: id, phaseOwner: ObjectIdentifier(phases), turn: turn)
        state = .active(bound, next)
        return next
    }

    /// Retires pending, claimed, bound and active evidence. A later human
    /// request needs a separately admitted intake, never a reactivated one.
    /// - Input: No arguments.
    /// - Output: None; the intake is terminally retired.
    /// - What: Prevent reuse of the original human and active attempt evidence.
    /// - Dependencies: The process-local intake state.
    package func retire() { state = .retired }

    /// - Input: Fresh registered owner state.
    /// - Output: True only for the unchanged original owner and an uncancelled task.
    /// - What: Prevent stale mode and route epochs from reviving an intake.
    /// - Dependencies: The captured owner state and Task cancellation.
    private func ownerCurrent(_ owner: OwnerState) -> Bool {
        !Task.isCancelled && owner == originOwner
    }

    /// - Input: An actual host claim source.
    /// - Output: Whether the claim is the original immediate reservation or queue item.
    /// - What: Confine intake to its captured destination before any binding.
    /// - Dependencies: Destination and ClaimSource.
    private func matchesDestination(_ claim: ClaimSource) -> Bool {
        switch (destination, claim) {
        case (.immediate(let expected), .immediate(let actual)): expected == actual
        case (.queued(let expected), .queued(let actual)): expected == actual.itemID
        default: false
        }
    }

    /// - Input: Two candidate bound-human values.
    /// - Output: Whether both identify this intake and the same persisted authorship.
    /// - What: Reject copied or foreign bound evidence.
    /// - Dependencies: The intake ID and TaskGuidanceOwnerReceipt.
    private func sameBound(_ lhs: BoundHuman, _ rhs: BoundHuman) -> Bool {
        lhs.intakeID == id && rhs.intakeID == id && lhs.authored == rhs.authored
    }

    /// - Input: A candidate turn and its exact phase center.
    /// - Output: True only for the original session, a valid distinct assistant and active nonterminal phase.
    /// - What: Reject mismatched or terminal attempts before any binding or reuse.
    /// - Dependencies: TurnPhaseCenter and the captured human receipt.
    private func turnCurrent(_ turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) -> Bool {
        guard turn.sessionID.map({ Data($0.utf8) }) == pending.scope.owner.sessionID,
              let assistant = turn.assistantID, Self.validIdentifier(assistant),
              Data(assistant.utf8) != pending.human.rowID else { return false }
        return phases.isActive(turn) && !phases.isOrdinaryTerminalReserved(turn)
    }

    /// - Input: A host row or logical identifier.
    /// - Output: Whether it is nonempty, bounded and has no NUL byte.
    /// - What: Reject malformed host identifiers before binding.
    /// - Dependencies: UTF-8 byte representation.
    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4_096 && !value.utf8.contains(0)
    }
}
