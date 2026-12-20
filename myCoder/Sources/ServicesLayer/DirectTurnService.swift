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
        onEvent: @escaping @Sendable (TurnEvent) async -> Void
    ) async throws -> TurnEngine.Completion {
        let engine: TurnEngine
        if let tools {
            let adapters = tools.engineAdapters()
            engine = TurnEngine(transport: transport, executor: adapters.executor,
                                approvals: adapters.approvals, repairer: repairer)
        } else {
            let disabled = UnattendedTools()
            engine = TurnEngine(transport: transport, executor: disabled, approvals: disabled)
        }
        let schemas = tools == nil ? nil : nativeTools
        let request = TurnRequest(messages: messages, model: model, tools: schemas,
                                  toolMessageStyle: schemas == nil ? .text : .native)
        let background: @Sendable () async -> [DirectChatMessage] = {
            guard let tools, let sessionID, let backgroundCommands else { return [] }
            let finished = await backgroundCommands.snapshot(sessionID: sessionID)
            return await MainActor.run {
                guard phases.isActive(turn) else { return [] }
                var injected: [DirectChatMessage] = []
                for task in finished where BackgroundCommandLogic.needsCompletionReport(
                    task, reported: tools.state.reportedBackgroundIDs) {
                    tools.state.reportedBackgroundIDs.insert(task.id)
                    let rendered = BackgroundCommandLogic.renderResult(
                        output: task.output, exitCode: task.exitCode ?? -1)
                    tools.state.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                    injected.append(DirectChatMessage(role: "user",
                        content: "[background result id=\(task.id)]\n" + rendered))
                }
                return injected
            }
        }
        let completion = try await engine.run(request, maxIterations: DirectTurnLoopLogic.maxIterations,
                             beforeIteration: background, userTimeline: userTimeline, onEvent: onEvent)
        let backgroundStart = userTimeline?.begin(.background)
        _ = await background()
        if let userTimeline, let backgroundStart {
            await onEvent(.console(userTimeline.finish(.background, since: backgroundStart)))
        }
        return completion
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
