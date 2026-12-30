import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Retained from the real send, not recaptured from a newly selected scene.
struct LegacyQualityReviewOwner {
    let turn: TurnPhaseCenter.Turn
    let predecessor: OrdinaryStoredHistoryScope
    let contextMode: CompletedQualityReviewGuard.ContextModeReceipt
    let agentMode: AgentMode
    let bridge: ObjectIdentifier
    let dispatchedGuidance: DispatchedTaskGuidanceReviewReceipt?
}

/// Main-actor lifetime shared by status, logical review and each physical fallback.
@MainActor final class LegacyQualityReviewLifetime {
    private let observe: @MainActor () -> Bool
    private(set) var retired = false

    init(observe: @escaping @MainActor () -> Bool) {
        self.observe = observe
    }

    /// - Input: the original immutable review and a fresh synchronous owner observation.
    /// - Output: true only while the original review remains current.
    /// - What: no retry, status or subsequent A/B/A observation revives a retired review.
    /// - Dependencies: Task cancellation and the exact owner's observation closure.
    func check() -> Bool {
        guard !retired, !Task.isCancelled, observe(), !Task.isCancelled else {
            retired = true
            return false
        }
        return true
    }
}

struct LegacyQualityReviewObservation {
    let terminalAnswer: Data
    let humanID: Data?
    let answer: String
    let toolEvidence: String
    let alreadyDone: String
    let effectiveRequest: String
    let acceptance: [String]
    let projectRoot: String?
    let planItems: [PlanTodoItem]
    let capturedReview: TaskGuidanceQualityReviewCapture?

    /// - Input: another complete observation of the same retained exact owner.
    /// - Output: whether all facts actually sent to the legacy reviewer still match.
    /// - What: compare ordered UTF-8 facts without canonical-equivalence aliases.
    /// - Dependencies: exact terminal bytes and complete plan items.
    func matches(_ other: Self) -> Bool {
        terminalAnswer == other.terminalAnswer && humanID == other.humanID && capturedReview == other.capturedReview
            && answer.utf8.elementsEqual(other.answer.utf8)
            && toolEvidence.utf8.elementsEqual(other.toolEvidence.utf8)
            && alreadyDone.utf8.elementsEqual(other.alreadyDone.utf8)
            && effectiveRequest.utf8.elementsEqual(other.effectiveRequest.utf8)
            && acceptance.map { Data($0.utf8) } == other.acceptance.map { Data($0.utf8) }
            && projectRoot.map { Data($0.utf8) } == other.projectRoot.map { Data($0.utf8) }
            && Self.planIdentity(planItems) == Self.planIdentity(other.planItems)
    }

    /// - Input: actual ordered plan items and their complete criteria/dependency fields.
    /// - Output: unambiguous bytes and list boundaries for exact comparison.
    /// - What: reject a changed plan even if its short visible label stayed identical.
    /// - Dependencies: PlanTodoItem and Data.
    private static func planIdentity(_ items: [PlanTodoItem]) -> [[Data]] {
        items.map { item in
            let fields = [item.id, item.title, item.status, item.todoStatus, item.isActive ? "1" : "0",
                          String(item.dependsOn.count)] + item.dependsOn
                + [String(item.acceptanceCriteria.count)] + item.acceptanceCriteria
            return fields.map { Data($0.utf8) }
        }
    }
}

extension ChatPanelView {
    /// - Input: exact saved owner already admitted before the actual send.
    /// - Output: receipt for the original owned context mode.
    /// - What: no new selection or preference may lend another chat's mode.
    /// - Dependencies: CompletedQualityReviewGuard.ContextModeReceipt and original defaults.
    @MainActor func captureLegacyQualityContextMode(predecessor: OrdinaryStoredHistoryScope)
        -> CompletedQualityReviewGuard.ContextModeReceipt? {
        CompletedQualityReviewGuard.ContextModeReceipt.capture(scope: predecessor, database: appState.databaseBridge.db,
            actualMode: appState.effectiveContextMode,
            inheritedMode: appState.preferences.inheritedContextMode(defaults: appState.defaults),
            hasInternalModel: !appState.environment.internalModels.models.isEmpty)
    }

    /// - Input: retained completed attempt and original saved owner from the direct send.
    /// - Output: exact review observation, nil if the attempt or owner changed.
    /// - What: keep background chats on their own registered project and never read another selected project.
    /// - Dependencies: actual phase, saved chat/DB scope, existing review aggregator.
    @MainActor func legacyQualityReviewObservation(owner: LegacyQualityReviewOwner, sessionID: String,
                                                    request: String) -> LegacyQualityReviewObservation? {
        guard !Task.isCancelled, ObjectIdentifier(appState.databaseBridge) == owner.bridge,
              owner.agentMode == appState.agentMode,
              owner.contextMode.remainsCurrent(sessionID: sessionID, database: appState.databaseBridge.db,
                  hasInternalModel: !appState.environment.internalModels.models.isEmpty),
              appState.pendingQuestionRequest?.sessionID.utf8.elementsEqual(sessionID.utf8) != true,
              isSettledOrdinaryPredecessorCurrent(owner.predecessor, sessionID: sessionID)
        else { return nil }
        let messages = messageStore.messages(in: sessionID)
        guard let terminal = CompletedQualityReviewGuard.latestAnswer(sessionID: sessionID,
            completedTurn: owner.turn, phases: appState.environment.turnPhases, messages: messages)
        else { return nil }
        let projectID = owner.predecessor.owner.storedProjectID
        let standalone = projectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        let root = standalone ? nil : appState.workspaces.first {
            $0.id.utf8.elementsEqual(projectID.utf8)
        }?.path
        guard standalone || root.map({ !$0.isEmpty }) == true else { return nil }

        if let receipt = owner.dispatchedGuidance {
            let scope = receipt.bound.pending.scope
            guard scope.storedOwner == owner.predecessor.owner, scope.storage == owner.predecessor.storage,
                  scope.owner.projectRoot == root.map({ Data($0.utf8) }), scope.agentMode == owner.agentMode,
                  scope.contextMode == owner.contextMode.effectiveMode else { return nil }
            let planItems = receipt.mayUseProjectPlan ? root.map { PlanTodoBridge.planItems(projectPath: $0) } ?? [] : []
            guard let capture = receipt.completedCapture(bridge: appState.databaseBridge, turn: owner.turn,
                phases: appState.environment.turnPhases, visibleAnswer: terminal.content, planItems: planItems) else { return nil }
            return .init(terminalAnswer: Data(terminal.content.utf8), humanID: receipt.bound.pending.human.rowID,
                answer: capture.answer, toolEvidence: capture.toolEvidence, alreadyDone: capture.alreadyDone,
                effectiveRequest: capture.request, acceptance: capture.acceptance, projectRoot: root,
                planItems: planItems, capturedReview: capture)
        }
        let planItems = root.map { PlanTodoBridge.planItems(projectPath: $0) } ?? []
        let finished = messages.filter(CompletedQualityReviewGuard.isCompletedAnswer)
        let aggregated = AnswerQualityGate.aggregateWork(turns: finished.map { message in
            (answer: message.content, evidence: TurnToolEvidence.toolsSection(parts: message.parts),
             alreadyDone: TurnToolEvidence.successfulCallsSummary(parts: message.parts))
        })
        // Existing uncaptured legacy path only; do not reinterpret retained typed authorship.
        let human = messages.filter {
            $0.role == .user && !$0.content.isEmpty && !AnswerQualityGate.isAutomaticContinuation($0.content)
        }
        let current = human.last
        guard current != nil || !AnswerQualityGate.isAutomaticContinuation(request) else { return nil }
        let effective = AnswerQualityGate.effectiveRequest(firstUser: human.first?.content ?? "",
                                                          current: current?.content ?? request)
        let acceptance = current?.parts.flatMap { part -> [String] in
            guard case .compiledContext(let audit) = part else { return [] }
            return TurnContextCompiler.acceptanceCriteria(inAudit: audit)
        } ?? []
        return .init(terminalAnswer: Data(terminal.content.utf8), humanID: current.map { Data($0.id.utf8) },
            answer: aggregated.answer, toolEvidence: aggregated.evidence, alreadyDone: aggregated.alreadyDone,
            effectiveRequest: effective, acceptance: acceptance, projectRoot: root,
            planItems: planItems, capturedReview: nil)
    }
}
