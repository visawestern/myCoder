import Foundation
import Synchronization
import MyCoderCore

/// A captured routed writer can ask only its original explicitly configured
/// repair model. Host correction feedback and global internal-model settings
/// are not original human input or authority.
package struct CapturedRoutedToolRepairer: TurnToolCallRepairing, Sendable {
    private let fence: CapturedRoutedToolRepairFence
    private let scope: CapturedToolCallRoleScope
    private let target: RotationTarget
    private let originalHuman: String
    private let context: ToolCallRepairContext
    private let post: CapturedToolCallRoleScope.Post
    private let journal: @MainActor @Sendable (TurnRouteJournalEntry) -> Void

    /// - Input: retained writer/human/role fence and original same-discovery contract.
    /// - Output: an isolated repair adapter or nil when there is no permitted schema.
    /// - What: require an explicit physical POST port; no mutable internal model or host prompt fallback.
    /// - Dependencies: captured route authorization and existing repair trace.
    @MainActor package init?(fence: CapturedRoutedToolRepairFence, contract: TurnToolContract,
        originalHuman: String, context: ToolCallRepairContext, post: @escaping CapturedToolCallRoleScope.Post,
        journal: @escaping @MainActor @Sendable (TurnRouteJournalEntry) -> Void) {
        guard let scope = CapturedToolCallRoleScope(contract: contract),
              !originalHuman.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              originalHuman.utf8.count <= 65_536 else { return nil }
        self.fence = fence
        self.scope = scope
        self.target = fence.route.target
        self.originalHuman = originalHuman
        self.context = context
        self.post = post
        self.journal = journal
    }

    /// - Input: actual writer's first stream receipt.
    /// - Output: no value; count one started original writer.
    /// - What: preserve repair incidence attribution.
    /// - Dependencies: ToolCallRepairStats.
    package func turnStarted() async {
        await context.stats.recordStartedTurn(model: context.model, turnID: context.turnID)
    }

    /// - Input: actual verified responding writer identity.
    /// - Output: no value.
    /// - What: observe the writer cohort independently of the repair model.
    /// - Dependencies: ToolCallRepairStats.
    package func observedResponse(from source: ToolCallRepairSource) async {
        await context.stats.recordObservedResponse(from: source, turnID: context.turnID)
    }

    /// - Input: engine's broken or announced tool response and history.
    /// - Output: one untrusted proposal or none.
    /// - What: forward to the exact captured repair path; do not infer human input from history.
    /// - Dependencies: attributed repair.
    package func repair(response: String, finishReason: String?, conversation: [DirectChatMessage])
        async -> (calls: [WebToolCall], timedOut: Bool) {
        await repair(response: response, finishReason: finishReason, conversation: conversation, source: nil)
    }

    /// - Input: model evidence, finish reason, engine history (deliberately ignored), diagnostics-only writer receipt.
    /// - Output: one proposal only while the original writer and explicit repair role are current.
    /// - What: do not repair output-limit cuts, call a fallback model, or report stale tool arguments.
    /// - Dependencies: exact schema scope and physical before/after authorization.
    package func repair(response: String, finishReason: String?, conversation _: [DirectChatMessage],
                        source: ToolCallRepairSource?) async -> (calls: [WebToolCall], timedOut: Bool) {
        guard await fence.isCurrent(), ToolCallRoleClient.shouldAsk(response: response),
              ToolCallRepairTrace.decision(wantsRepair: true, finishReason: finishReason) == .attempt
        else { return ([], false) }
        let trace = context.attributed(to: source)
        let language = trace.language ?? .english
        await trace.log(ToolCallRepairTrace.startLine(stage: .toolCallRole, language: language))
        let receipt = PhysicalReceipt()
        let outcome = await send(response: response, receipt: receipt, trace: trace)
        guard let startedAt = receipt.started.withLock({ $0 }) else { return ([], false) }
        await trace.stats.recordRepair(model: trace.model, turnID: trace.turnID, source: trace.source)
        let counts = await trace.stats.incidence(model: trace.model, source: trace.source)
        let current = await fence.isCurrent()
        let safeOutcome = current ? outcome : .failed("captured repair route or owner retired")
        await trace.log(ToolCallRepairTrace.resultLine(stage: .toolCallRole, outcome: safeOutcome,
            duration: max(0, trace.now().timeIntervalSince(startedAt)), timeout: ToolCallRoleClient.requestTimeout,
            model: trace.model, turnsWithRepair: counts.repaired, startedTurns: counts.started,
            source: trace.source, language: language))
        guard current, await publish(outcome, trace: trace, startedAt: startedAt) else { return ([], false) }
        return (outcome.calls, outcome == .timedOut)
    }

    private final class PhysicalReceipt: Sendable {
        let started = Mutex<Date?>(nil)
    }

    /// - Input: the working model's evidence and this request's private actual-dispatch receipt.
    /// - Output: an untrusted model proposal or bounded non-sensitive failure.
    /// - What: check ownership immediately before and after actual I/O and never use history as human input.
    /// - Dependencies: mandatory authorization in CapturedToolCallRoleScope.
    private func send(response: String, receipt: PhysicalReceipt, trace: ToolCallRepairContext) async -> ToolCallRepairOutcome {
        do {
            let call = try await scope.send(target: target, originalHuman: originalHuman,
                modelResponse: response, authorize: { try fence.authorize() }, post: { request in
                    try await DirectRequestDispatch.check({ try fence.authorize() })
                    receipt.started.withLock { $0 = trace.now() }
                    return try await post(request)
                })
            return call.map { .repaired([$0]) } ?? .noCalls
        } catch {
            if ToolCallRepairTrace.isTimeout(error) { return .timedOut }
            if error is CancellationError || error is DirectRouteInvalidated { return .failed("captured repair route or owner retired") }
            return .failed("captured repair request failed")
        }
    }

    /// - Input: actual scoped outcome, retained turn diagnostics and physical request start.
    /// - Output: true while same owner may observe the proposal after the journal callback.
    /// - What: no stale result or arguments can appear as a completed repair in another chat.
    /// - Dependencies: same actor-owned fence and original route journal.
    @MainActor private func publish(_ outcome: ToolCallRepairOutcome, trace: ToolCallRepairContext, startedAt: Date) -> Bool {
        guard fence.isCurrent() else { return false }
        journal(.init(id: UUID().uuidString, sessionID: trace.sessionID, role: .toolCall,
            assignment: fence.route.assignment, startedAt: startedAt, finishedAt: trace.now(),
            inputArtifacts: ["execution"], result: outcome.calls.first?.name, usage: nil,
            rawResponses: nil, error: outcome.failureSummary))
        return fence.isCurrent()
    }
}

/// Production only: explicit repair POST with no application credential/cookie
/// or redirect fallback. Synthetic callers always supply their own transport.
package enum CapturedRoutedRepairHTTP {
    /// - Input: one already authorized exact repair URLRequest.
    /// - Output: physical response without following any redirect.
    /// - What: use a private session; never send a second request to a replacement route.
    /// - Dependencies: existing URLSession and no-redirect delegate.
    package static func post(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request, delegate: NoRedirect())
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        /// - Input: HTTP redirect proposed by the physical session.
        /// - Output: nil, preserving the original route boundary.
        /// - What: do not follow another endpoint using this repair request.
        /// - Dependencies: URLSessionTaskDelegate.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
