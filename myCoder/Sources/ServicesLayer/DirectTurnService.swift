import Foundation
import MyCoderCore

/// Direct entry point shared by interactive sessions and unattended API clients.
@MainActor
package enum DirectTurnService {
    /// - Input: Captured messages, transport, optional interactive runtime and event consumer.
    /// - Output: Events until completion, cancellation or transport failure.
    /// - What: Runs one engine with the same iteration budget and protocol for both callers.
    /// - Dependencies: TurnEngine, LocalTurnToolRuntime, BackgroundCommandCenter.
    package static func run(
        messages: [DirectChatMessage], model: String, nativeTools: [ToolSchema]? = nil,
        transport: any ChatTransport, tools: LocalTurnToolRuntime? = nil,
        repairer: (any TurnToolCallRepairing)? = nil, sessionID: String?,
        phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn,
        backgroundCommands: BackgroundCommandCenter? = nil,
        userTimeline: TurnTimeline? = nil,
        historyCapture: OrdinaryWireTurnCapture? = nil,
        onEvent: @escaping @Sendable (TurnEvent) async -> Void
    ) async throws -> TurnEngine.Completion {
        let engine: TurnEngine
        if let tools {
            let adapters = tools.engineAdapters(capturePhysicalReadEvidence: historyCapture != nil)
            engine = TurnEngine(transport: transport, executor: adapters.executor,
                                approvals: adapters.approvals, repairer: repairer)
        } else {
            let disabled = UnattendedTools()
            engine = TurnEngine(transport: transport, executor: disabled, approvals: disabled)
        }
        let schemas = tools == nil ? nil : nativeTools
        let request = TurnRequest(messages: messages, model: model, tools: schemas,
                                  toolMessageStyle: schemas == nil ? .text : .native)
        let background: @Sendable () async -> TurnIterationInput = {
            guard let tools, let sessionID, let backgroundCommands else { return .init() }
            let finished = await backgroundCommands.snapshot(sessionID: sessionID)
            return await MainActor.run {
                guard phases.isActive(turn) else { return .init() }
                let input = completedBackgroundInput(finished, state: tools.state)
                if !input.messages.isEmpty { tools.invalidateRepeatFailureStreak() }
                return input
            }
        }
        let completion = try await engine.run(request, maxIterations: DirectTurnLoopLogic.maxIterations,
                             beforeIteration: background, userTimeline: userTimeline,
                             historyCapture: historyCapture, onEvent: onEvent)
        let backgroundStart = userTimeline?.begin(.background)
        _ = await background()
        if let userTimeline, let backgroundStart {
            await onEvent(.console(userTimeline.finish(.background, since: backgroundStart)))
        }
        return completion
    }

    /// - Input: scoped background snapshots and the state of the current turn.
    /// - Output: the host-labelled messages newly ready for the next request.
    /// - What: marks delivered task IDs once and keeps UI receipts separate
    ///   from external provenance passed into the engine.
    /// - Dependencies: `BackgroundCommandLogic`, `TurnIterationInput`.
    package static func completedBackgroundInput(
        _ snapshots: [BackgroundCommandTask], state: DirectTurnEngineState
    ) -> TurnIterationInput {
        var messages: [DirectChatMessage] = []
        for task in snapshots where BackgroundCommandLogic.needsCompletionReport(
            task, reported: state.reportedBackgroundIDs) {
            state.reportedBackgroundIDs.insert(task.id)
            state.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
            messages.append(BackgroundCommandLogic.modelCompletionMessage(for: task))
        }
        return TurnIterationInput(messages: messages,
                                  firstExternalSource: messages.isEmpty ? nil : UntrustedToolOutput.backgroundSource)
    }

    /// Without a presenter even a text-encoded call cannot run a local tool.
    private struct UnattendedTools: TurnToolExecuting, TurnApprovalGate {
        /// - Input: Proposed tool and arguments.
        /// - Output: Denial for the model.
        /// - What: Requires an interactive session for local actions.
        /// - Dependencies: TurnApprovalVerdict.
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            .deny(reason: "Tools are unavailable in headless chat. Answer with text only.")
        }

        /// - Input: Unadvertised tool call.
        /// - Output: Static refusal.
        /// - What: Provides no access to an executor without a UI approval gate.
        /// - Dependencies: WebToolCall.
        func execute(_ call: WebToolCall) async -> String { "Tools unavailable" }
    }
}
