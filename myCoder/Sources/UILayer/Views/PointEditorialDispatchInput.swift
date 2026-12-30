import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Separate from task-profile eligibility: even a legacy direct project goal
/// must not send a stale editorial appendix. Does not authorize tools or a route.
@MainActor
package struct PointEditorialDispatchInput {
    let editorial: PointGuidePreparation.Editorial
    let recording: ContextCollectionRecordingOwner
    let expected: TaskGuidancePointExpected
    let stored: TaskGuidancePointStoredObservation
    let attempt: UUID

    /// - Input: one actual local editorial supplement and the just-persisted send.
    /// - Output: exact physical user/shell observation, or nil without a safe binding.
    /// - What: bind the original edited request and native visit independent of GA1 profile.
    /// - Dependencies: point snapshot, captured project owner and bounded Storage suffix.
    static func bind(_ editorial: PointGuidePreparation.Editorial, prepared: DirectSendPreparationResult,
        snapshot: PointRequestSnapshot?, rawPrompt: String, modelText: String,
        preparation: SendContextPreparation, parts: [MessagePartContent], knownNotice: Message?,
        report: ContextAssemblyReport?, panel: ChatPanelView, turn: TurnPhaseCenter.Turn) -> Self? {
        guard let snapshot, let scope = prepared.ordinaryPredecessorScope,
              let recording = prepared.collectionRecordingOwner, let material = recording.materialPresentation,
              material.storage == scope.storage, prepared.capturedRoutingMode == .single,
              preparation.onlyCurrentRequest, panel.stillOwnsPointSelection(prepared),
              editorial.owner.matchesPrompt(rawPrompt), editorial.owner.bridgeIdentity == recording.visit.bridgeIdentity,
              editorial.owner.generation == scope.storage.generation,
              editorial.owner.sceneID == recording.visit.sceneID, editorial.owner.feedVisit == recording.visit.feedVisitID,
              editorial.owner.requestID.utf8.elementsEqual(snapshot.requestID.utf8),
              editorial.owner.userID.utf8.elementsEqual(snapshot.userID.utf8),
              editorial.owner.assistantID.utf8.elementsEqual(snapshot.assistantID.utf8),
              editorial.owner.scope.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8),
              editorial.owner.scope.projectRoot.utf8.elementsEqual(scope.owner.storedDirectory.utf8),
              editorial.owner.mode == snapshot.mode, editorial.owner.observedAt == snapshot.recordedAt,
              modelText.utf8.elementsEqual(editorial.supplement.userText.utf8),
              PointSkillRecommendationProjection.digest(preparation.modelText) == editorial.supplement.baseUserTextSHA256,
              snapshot.guides?.filter({ $0.status == .included }).count == 1,
              snapshot.guides?.contains(where: { matches($0, editorial: editorial) }) == true,
              turn.sessionID?.utf8.elementsEqual(scope.owner.sessionID.utf8) == true,
              turn.assistantID?.utf8.elementsEqual(snapshot.assistantID.utf8) == true else { return nil }
        let audit = parts.compactMap { part -> String? in
            if case .compiledContext(let body) = part { return body }
            return nil
        }
        guard audit.count == 1, audit.count == parts.count else { return nil }
        let expected = TaskGuidancePointExpected(request: snapshot, rawPrompt: rawPrompt, compiledContext: audit[0],
            contextSummary: SendContextPreparationLogic.summary(preparation), knownNotice: knownNotice, assistantReport: report)
        do {
            let observed = try panel.appState.databaseBridge.db.readTaskGuidancePointStored(owner: scope.owner,
                expectedStorage: scope.storage, expected: expected)
            guard editorial.matchesOriginalHuman(observed) else { return nil }
            let result = Self(editorial: editorial, recording: recording, expected: expected, stored: observed,
                              attempt: turn.ordinaryWireAttemptID)
            return result.current(panel: panel, turn: turn) ? result : nil
        } catch { return nil }
    }

    /// - Input: saved guide receipt and original exact editorial supplement.
    /// - Output: true only for the one included reviewed edition and appendix bytes.
    /// - What: refuse an invented or altered included receipt.
    /// - Dependencies: pinned edition/source and prepared text digest.
    private static func matches(_ guide: PointRequestSnapshot.Guide,
                                editorial: PointGuidePreparation.Editorial) -> Bool {
        let supplement = editorial.supplement, edition = supplement.edition
        return guide.status == .included && guide.id.utf8.elementsEqual(edition.guideID.utf8)
            && guide.version.utf8.elementsEqual(edition.versionLabel.utf8)
            && guide.source.utf8.elementsEqual((edition.sourceOrigin + "/" + edition.sourceLocator).utf8)
            && guide.revision.utf8.elementsEqual(edition.sourceRevision.utf8)
            && guide.editionSHA256 == edition.bodySHA256 && guide.preparedTextSHA256 == supplement.preparedUserTextSHA256
            && guide.noteSHA256 == PointSkillRecommendationProjection.digest(supplement.renderedNote)
            && guide.note?.utf8.elementsEqual(supplement.renderedNote.utf8) == true
    }

    /// - Input: current mounted panel and same active turn.
    /// - Output: exact same native visit and original active saved owner.
    /// - What: never recapture after selection, schema or mode changes.
    /// - Dependencies: context recording, presentation storage and phase nonce.
    func current(panel: ChatPanelView, turn: TurnPhaseCenter.Turn) -> Bool {
        let bridge = panel.appState.databaseBridge
        return !Task.isCancelled && panel.appState.environment.turnPhases.isActive(turn)
            && turn.ordinaryWireAttemptID == attempt
            && turn.sessionID?.utf8.elementsEqual(stored.owner.sessionID.utf8) == true
            && turn.assistantID?.utf8.elementsEqual(expected.request.assistantID.utf8) == true
            && ObjectIdentifier(bridge) == editorial.owner.bridgeIdentity
            && (panel.messageStore.dbBridge as? DatabaseBridge) === bridge
            && panel.appState.modelRoutingConfiguration.mode == .single
            && panel.appState.effectiveContextMode == editorial.owner.mode
            && panel.appState.presentation.projectlessBindingSelectionGeneration == editorial.owner.selectionVisit
            && panel.contextCollectionRecordingVisit(sessionID: turn.sessionID,
                projectRoot: stored.owner.storedDirectory) == recording.visit
            && PointMaterialPresentationStamp(presentation: panel.commandPresentationOwner(),
                visit: recording.visit) == recording.materialPresentation
    }
}

@MainActor
final class PointEditorialDispatchFence {
    private let input: PointEditorialDispatchInput
    private var admitted = false
    private(set) var physicallyStarted = false

    init(input: PointEditorialDispatchInput) { self.input = input }

    /// - Input: actual direct request owner, active phase and immutable user bytes.
    /// - Output: local refusal or pending first physical dispatch.
    /// - What: prevent a hidden, revised or replaced editorial note after compilation;
    ///   later rounds retain the already-sent chronological input.
    /// - Dependencies: exact suffix, reviewed shelf witness and physical request-start event.
    func authorize(panel: ChatPanelView, turn: TurnPhaseCenter.Turn, modelText: String) throws {
        guard panel.appState.environment.turnPhases.isActive(turn), turn.ordinaryWireAttemptID == input.attempt,
              modelText.utf8.elementsEqual(input.editorial.supplement.userText.utf8) else { throw DirectRouteInvalidated() }
        if physicallyStarted { return }
        admitted = false
        do {
            let db = panel.appState.databaseBridge.db
            guard input.current(panel: panel, turn: turn),
                  try db.readTaskGuidancePointStored(owner: input.stored.owner,
                    expectedStorage: input.stored.storage, expected: input.expected) == input.stored,
                  try input.editorial.isCurrent(database: db), input.current(panel: panel, turn: turn)
            else { throw DirectRouteInvalidated() }
        } catch { throw DirectRouteInvalidated() }
        admitted = true
    }

    /// - Input: actual transport start and active exact turn.
    /// - Output: first physical evidence, never a preliminary claim.
    /// - What: preserve original chronology after real dispatch only.
    /// - Dependencies: pending authorization and phase nonce.
    func observeRequestStarted(turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) {
        if admitted, phases.isActive(turn), turn.ordinaryWireAttemptID == input.attempt { physicallyStarted = true }
    }

    /// - Input: original unsent shell of the independent legacy/direct path.
    /// - Output: local terminal refusal; only exact same stored shell is retired.
    /// - What: no generic persistence if owner/row changed before dispatch.
    /// - Dependencies: same compare-and-set used by the guided Point path.
    func retire(panel: ChatPanelView, turn: TurnPhaseCenter.Turn) {
        let phases = panel.appState.environment.turnPhases
        guard phases.isActive(turn), turn.ordinaryWireAttemptID == input.attempt else { return }
        let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(panel.appState.appLanguage)
        panel.messageStore.retireUnsentPointAssistantShell(for: turn, phases: phases, reason: reason) {
            let bridge = panel.appState.databaseBridge
            guard ObjectIdentifier(bridge) == input.editorial.owner.bridgeIdentity,
                  (panel.messageStore.dbBridge as? DatabaseBridge) === bridge else { return }
            do { try bridge.db.retireTaskGuidancePointUnsent(input.stored, expected: input.expected, reason: reason) }
            catch { return }
        }
        if phases.isActive(turn) { _ = phases.move(to: .failed(reason: reason), for: turn) }
        panel.clearOpenAIDirectPresentation(for: turn)
    }
}

extension ChatPanelView {
    /// - Input: optional actual prepared editorial and complete current user/compiler evidence.
    /// - Output: exact bound direct dispatch input, or nil if unavailable.
    /// - What: a metadata-only result never creates an editorial send fence.
    /// - Dependencies: original approved supplement and already persisted suffix.
    func bindEditorialDispatch(_ guide: PointGuidePreparation.Result, prepared: DirectSendPreparationResult,
        snapshot: PointRequestSnapshot?, rawPrompt: String, preparation: SendContextPreparation,
        parts: [MessagePartContent], knownNotice: Message?, report: ContextAssemblyReport?,
        turn: TurnPhaseCenter.Turn) -> PointEditorialDispatchInput? {
        guide.editorial.flatMap { PointEditorialDispatchInput.bind($0, prepared: prepared, snapshot: snapshot,
            rawPrompt: rawPrompt, modelText: guide.text, preparation: preparation, parts: parts, knownNotice: knownNotice,
            report: report, panel: self, turn: turn) }
    }
}
