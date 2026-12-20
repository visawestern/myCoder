import Foundation
import MyCoderCore

/// One-shot model requests used alongside the tool loop. UI and headless
/// callers use the same prompts, model selection and failure policies.
package struct TurnSupportModels: Sendable {
    enum Policy: Sendable { case standard, rotation }
    typealias Complete = @Sendable ([DirectChatMessage], Policy) async throws -> String
    private let complete: Complete

    /// - Input: completion port for the internal model list.
    /// - Output: requests that require no mounted view or selected session.
    /// - What: permits deterministic checks without changing the user's models.
    /// - Dependencies: DirectChatMessage.
    init(complete: @escaping Complete) {
        self.complete = complete
    }

    package static let live = TurnSupportModels { messages, policy in
        switch policy {
        case .standard:
            return try await InternalModelRunner.complete(messages: messages)
        case .rotation:
            return try await InternalModelRunner.complete(messages: messages, timeout: 60, rounds: 1)
        }
    }

    package var goalVerifier: GoalVerificationService {
        GoalVerificationService(transport: answer)
    }

    package var rollbackAuditor: RollbackCoordinator.Auditor { answer }

    /// - Input: system instructions and user data from the domain service.
    /// - Output: raw answer, including invalid answers for the domain parser.
    /// - What: keeps instructions and evidence in separate messages.
    /// - Dependencies: InternalModelRunner.
    private func answer(system: String, user: String) async throws -> String {
        try await complete([DirectChatMessage(role: "system", content: system),
                            DirectChatMessage(role: "user", content: user)], .standard)
    }

    /// - Input: the task provided by the customer.
    /// - Output: a modular specification for CEOSpecDecomposer.
    /// - What: requests explicit requirements, acceptance criteria and sources.
    /// - Dependencies: answer(system:user:).
    package func specification(_ task: String) async throws -> String {
        try await answer(system: """
        You are the CEO agent. Produce a complete technical specification as standalone
        modules. Use "## MOD-ID: Title" headings and lines parent:, children:,
        source:, test:, - REQ:, - AC:. Acceptance criteria must be binary.
        Never invent source facts; write source-required: true when missing.
        """, user: task)
    }

    /// - Input: model name and a provider error from the active attempt.
    /// - Output: retry, switch or nil to let the rotation rules decide.
    /// - What: asks for a short verdict with a bounded error sample and timeout.
    /// - Dependencies: RotationAdviceParser, InternalModelRunner.
    package func rotationAdvice(model: String, error: String) async -> RotationAdvice? {
        let prompt = """
        A coding model "\(model)" failed a request with this error:
        \(error.prefix(800))
        Should the turn retry the same model (temporary problem) or switch to the next model in the rotation list (the model is down, limited or broken)?
        Answer with one word: RETRY or SWITCH.
        """
        do {
            let text = try await complete([DirectChatMessage(role: "user", content: prompt)], .rotation)
            return RotationAdviceParser.parse(text)
        } catch {
            // Advice is optional. The rotation runner owns cancellation and fallback.
            return nil
        }
    }
}

/// Reads the orchestrator's one-word answer.
package enum RotationAdviceParser {
    /// - Input: ответ модели. - Output: совет или nil.
    /// - What: ищет SWITCH/RETRY; оба или ни одного — nil. - Dependencies: нет.
    package static func parse(_ text: String) -> RotationAdvice? {
        let upper = text.uppercased()
        let wantsSwitch = upper.contains("SWITCH")
        let wantsRetry = upper.contains("RETRY")
        if wantsSwitch == wantsRetry { return nil }
        return wantsSwitch ? .switchModel : .retry
    }
}

extension RoleJournaledRequest {
    /// - Input: captured model configuration, provider catalog, session and journal.
    /// - Output: summary transport for the current compaction.
    /// - What: pins the compaction role and names the input for diagnostics.
    /// - Dependencies: ConversationSummarizer, RoleJournaledRequest.
    package static func compactionTransport(
        configuration: ModelRoutingConfiguration, primary: ModelAssignment,
        context: RoleTransportContext, sessionID: String?,
        journal: @escaping @MainActor @Sendable (TurnRouteJournalEntry) -> Void
    ) -> ConversationSummarizer.Transport {
        let request = RoleJournaledRequest(
            role: .compaction, configuration: configuration, primary: primary,
            context: context, sessionID: sessionID, inputArtifact: "conversation-summary", journal: journal)
        return { prompt in try await request.send(prompt) }
    }

    /// - Input: captured model configuration, provider catalog, session and journal.
    /// - Output: the planning transport, or nil for single-model routing.
    /// - What: preserves message order and lets invalid assignments fail visibly.
    /// - Dependencies: RoleJournaledRequest, DirectChatMessage.
    package static func planningTransport(
        configuration: ModelRoutingConfiguration, primary: ModelAssignment,
        context: RoleTransportContext, sessionID: String?,
        journal: @escaping @MainActor @Sendable (TurnRouteJournalEntry) -> Void
    ) -> (@Sendable ([DirectChatMessage]) async throws -> String)? {
        guard configuration.mode == .perRole else { return nil }
        let request = RoleJournaledRequest(
            role: .planning, configuration: configuration, primary: primary,
            context: context, sessionID: sessionID, inputArtifact: "context-planner", journal: journal)
        return { messages in
            try await request.send(messages
                .map { "\($0.role.uppercased()): \($0.content)" }
                .joined(separator: "\n\n"))
        }
    }
}
