import Foundation
import MyCoderCore
import MyCoderStorage

/// Same frozen task profile, but Point/Orchestrator use their own saved compiled receipt and exact completed row.
/// No H05 history or provider telemetry is invented.
package struct PointDispatchedTaskGuidanceReviewReceipt: Sendable, Equatable {
    package let scope: TaskGuidanceOwnerReceipt.Scope
    package let humanID: Data
    private let plan: TaskGuidanceCardPlan.Plan
    private let stored: TaskGuidancePointStoredObservation
    private let expected: TaskGuidancePointExpected
    private let attemptID: UUID
    private let expectedIdentity: [Data?]

    /// Input is the actual bound post-compiler receipt retained at requestStarted, not a current selection.
    package init?(authored: TaskGuidanceOwnerReceipt.AuthoredObservation, plan: TaskGuidanceCardPlan.Plan,
                  stored: TaskGuidancePointStoredObservation, expected: TaskGuidancePointExpected,
                  turn: TurnPhaseCenter.Turn, physicallyStarted: Bool) {
        let pending = authored.pending
        let scope = pending.scope
        let receipt = plan.receipt
        guard physicallyStarted, scope.contextMode != .normal,
              authored.matchesPointStored(stored), expected.request.mode == scope.contextMode,
              turn.sessionID.map({ Data($0.utf8) }) == scope.owner.sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == Data(expected.request.assistantID.utf8),
              pending.matchesBeforeAdmission(scope: scope, userID: expected.request.userID, prompt: expected.rawPrompt),
              receipt.taskOwner == scope.owner, receipt.mode == scope.agentMode,
              receipt.stageContext == scope.stage, receipt.currentRequestSHA256 == pending.human.promptSHA256,
              let identity = Self.identity(expected) else { return nil }
        self.scope = scope
        humanID = pending.human.rowID
        self.plan = plan
        self.stored = stored
        self.expected = expected
        attemptID = turn.ordinaryWireAttemptID
        expectedIdentity = identity
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope && lhs.humanID == rhs.humanID && lhs.plan == rhs.plan
            && lhs.stored == rhs.stored && lhs.attemptID == rhs.attemptID && lhs.expectedIdentity == rhs.expectedIdentity
    }

    package var mayUseProjectPlan: Bool {
        switch plan.receipt.recommendation.recommendedProfile {
        case .conversation, .brainstorm, .research, .deepResearch, .codeReview: false
        case .projectArchitecture, .atomicTaskPlanning, .implementation, .repair, .testing: true
        }
    }

    /// - Input: previously admitted exact compiler expectation.
    /// - Output: bytewise typed receipt identity, or nil if encoding fails.
    /// - What: freeze the original data; do not reclassify its prompt.
    /// - Dependencies: canonical sorted-key JSON and exact UTF-8.
    private static func identity(_ expected: TaskGuidancePointExpected) -> [Data?]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return [try encoder.encode(expected.request), Data(expected.rawPrompt.utf8),
                expected.compiledContext.map { Data($0.utf8) }, Data(expected.contextSummary.utf8),
                expected.knownNoticeID.map { Data($0.utf8) }, expected.knownNoticeBody.map { Data($0.utf8) },
                try expected.assistantReport.map { try encoder.encode($0) }]
        } catch { return nil }
    }

    /// - Input: original phase, exact bridge, actual visible answer and applicable plan.
    /// - Output: typed review evidence of the current persisted Point pair, or nil.
    /// - What: review only the exact successfully completed dispatched attempt, not a selected foreign chat.
    /// - Dependencies: readCompletedTaskGuidancePoint and original frozen task-guidance plan.
    @MainActor package func completedCapture(bridge: DatabaseBridge, turn: TurnPhaseCenter.Turn,
        phases: TurnPhaseCenter, visibleAnswer: String, planItems: [PlanTodoItem]) -> TaskGuidanceQualityReviewCapture? {
        guard !Task.isCancelled, ObjectIdentifier(bridge) == scope.bridge,
              phases.turn(for: turn.sessionID) == turn, phases.phase(for: turn.sessionID) == .finished,
              turn.ordinaryWireAttemptID == attemptID,
              turn.sessionID.map({ Data($0.utf8) }) == scope.owner.sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == Data(expected.request.assistantID.utf8),
              let saved = try? bridge.db.readCompletedTaskGuidancePoint(stored, expected: expected), // best-effort: stale or unreadable terminal evidence cannot authorize review.
              saved.answer.utf8.elementsEqual(visibleAnswer.utf8), !Task.isCancelled else { return nil }
        let tools = saved.assistantParts.filter { $0.type == "tool_call" }
        guard tools.allSatisfy({ $0.toolName != nil && $0.toolArgs != nil }) else { return nil }
        let parts: [MessagePartContent] = tools.compactMap { row in
            guard let name = row.toolName, let args = row.toolArgs else { return nil }
            return .toolCall(name: name, args: args, result: row.toolResult, callID: row.toolCallId)
        }
        // No extra criteria from quoted or model-generated compiled material; explicit applicable plan remains separate.
        return .init(plan: plan, currentOwner: scope.owner, currentMode: scope.agentMode,
            currentStage: scope.stage, latestHumanPrompt: saved.authoredText, request: saved.authoredText,
            answer: saved.answer, toolEvidence: TurnToolEvidence.toolsSection(parts: parts), acceptance: [],
            alreadyDone: TurnToolEvidence.successfulCallsSummary(parts: parts), planItems: planItems)
    }
}

/// Common review interface, preserving each route's distinct actual terminal proof.
package enum RetainedTaskGuidanceReviewReceipt: Sendable, Equatable {
    case ordinary(DispatchedTaskGuidanceReviewReceipt)
    case point(PointDispatchedTaskGuidanceReviewReceipt)

    package var scope: TaskGuidanceOwnerReceipt.Scope {
        switch self {
        case .ordinary(let value): value.bound.pending.scope
        case .point(let value): value.scope
        }
    }

    package var humanID: Data {
        switch self {
        case .ordinary(let value): value.bound.pending.human.rowID
        case .point(let value): value.humanID
        }
    }

    package var mayUseProjectPlan: Bool {
        switch self {
        case .ordinary(let value): value.mayUseProjectPlan
        case .point(let value): value.mayUseProjectPlan
        }
    }

    /// - Input: retained route-specific receipt, exact completed phase and current answer/plan.
    /// - Output: typed evidence when the original route proves current completion, otherwise nil.
    /// - What: dispatch to the retained receipt; do not substitute another route's proof.
    /// - Dependencies: ordinary and Point completed-capture implementations.
    @MainActor package func completedCapture(bridge: DatabaseBridge, turn: TurnPhaseCenter.Turn,
        phases: TurnPhaseCenter, visibleAnswer: String, planItems: [PlanTodoItem]) -> TaskGuidanceQualityReviewCapture? {
        switch self {
        case .ordinary(let value):
            value.completedCapture(bridge: bridge, turn: turn, phases: phases, visibleAnswer: visibleAnswer, planItems: planItems)
        case .point(let value):
            value.completedCapture(bridge: bridge, turn: turn, phases: phases, visibleAnswer: visibleAnswer, planItems: planItems)
        }
    }
}
