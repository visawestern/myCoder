import Foundation

import MyCoderCore
import MyCoderStorage

/// Подготовка отправки: MCP-discovery эмулированных маршрутов и создание
/// assistant-сообщения хода (вынесено из `ChatPanelView+DirectSend.swift`
/// ради лимита строк файла).
extension ChatPanelView {
    /// Подключить MCP-серверы для эмулированного маршрута.
    ///
    /// - Input: `route` — транспорт хода; `sessionID` — чат (для консоли).
    /// - Output: живые дескрипторы, свидетели того же обнаружения и строки
    ///   недоступных серверов с причинами; для native-маршрутов — пусто.
    /// - What: серверы из `mcp.json` подключаются ОДИН раз на сессию
    ///   рантайма параллельно с таймаутом на сервер; медленный сервер не
    ///   блокирует остальные и честно попадает в unavailable.
    /// - Dependencies: `LiveMCPRuntime`, `AgentResourcesLoader`, `ChatConsoleLog`.
    package func discoverMCPForRoute(
        _ route: SendRoute, sessionID: String?
    ) async -> (tools: [MCPToolDescriptor], bindings: [CapturedTurnToolAdmission.MCPBinding], unavailable: [String]) {
        let result = await Self.mcpCatalogWithBindings(for: route, mcp: appState.environment.toolServices.mcp)
        if !result.unavailable.isEmpty {
            await appState.environment.console.record(
                sessionID,
                "MCP unavailable: \(result.unavailable.joined(separator: "; "))"
            )
        }
        return result
    }

    /// - Input: маршрут хода или его превью.
    /// - Output: разрешённые дескрипторы и причины недоступности серверов.
    /// - What: использует общий кэш обнаружения. Превью не пишет в журнал хода.
    /// - Dependencies: LiveMCPRuntime, AgentResourcesLoader.
    nonisolated package static func mcpCatalog(
        for route: SendRoute, mcp: LiveMCPRuntime
    ) async -> (tools: [MCPToolDescriptor], unavailable: [String]) {
        let result = await mcpCatalogWithBindings(for: route, mcp: mcp)
        // Preview projects only the existing descriptor catalog, not execution authority.
        return (result.tools, result.unavailable)
    }

    /// - Input: actual route and its already selected runtime.
    /// - Output: descriptors and original witnesses returned by a single discovery transaction.
    /// - What: retain the connection evidence instead of resolving advertised names later.
    /// - Dependencies: LiveMCPRuntime.discoverBound, AgentResourcesLoader.
    private nonisolated static func mcpCatalogWithBindings(
        for route: SendRoute, mcp: LiveMCPRuntime
    ) async -> (tools: [MCPToolDescriptor], bindings: [CapturedTurnToolAdmission.MCPBinding], unavailable: [String]) {
        switch route {
        case .openAICompatible:
            let servers = AgentResourcesLoader.loadMCPServers().filter(\.isEnabled)
            let discovered = await mcp.discoverBound(servers: servers)
            let unavailable = discovered.failures.keys.sorted().map { serverID in
                "\(serverID) (\(discovered.failures[serverID] ?? ""))"
            }
            return (discovered.tools, discovered.bindings, unavailable)
        default:
            return ([], [], [])
        }
    }

    /// Создать (или оживить для retry) пустое assistant-сообщение хода.
    ///
    /// - Input: `turn` — точный ход и его чат; `retry` — ход
    ///   повторяет существующее сообщение; `contextAssemblyReport` —
    ///   отчёт сборки контекста для спойлера первым в сообщении.
    /// - Output: нет (мутирует стор сообщений и текущий id).
    /// - What: свежий ход создаёт сообщение со спойлером сборки контекста;
    ///   retry сбрасывает контент и заменяет спойлер новым отчётом.
    /// - Dependencies: `MessageResponseMergeLogic.upsertContextAssemblyPart`.
    @MainActor
    package func beginAssistantMessage(
        turn: TurnPhaseCenter.Turn,
        retry: Bool,
        phase: TurnPhase,
        contextAssemblyReport: ContextAssemblyReport?,
        recordedPreparation: RecordedLocalPreparationReceipt? = nil
    ) {
        let phases = appState.environment.turnPhases
        guard let assistantID = turn.assistantID, phases.isActive(turn) else { return }
        let sessionID = turn.sessionID
        let recording = recordedPreparation.map { RecordedLocalPreparationRowWrite(receipt: $0, phases: phases) }
        currentAssistantTurn = turn
        currentAssistantMessageID = assistantID
        if !retry {
            var initialParts: [MessagePartContent] = []
            if let contextAssemblyReport {
                initialParts.append(.contextAssembly(contextAssemblyReport))
            }
            messageStore.append(
                Message(id: assistantID, role: .assistant, content: "",
                        isStreaming: phase.isActive, parts: initialParts),
                to: sessionID, recordingLocalPreparation: recording
            )
        } else {
            _ = messageStore.updateLiveAssistantReply(for: turn, phases: phases,
                recordingLocalPreparation: recording) { message in
                message.beginRetry(isStreaming: phase.isActive)
                if let contextAssemblyReport {
                    MessageResponseMergeLogic.upsertContextAssemblyPart(
                        &message.parts,
                        report: contextAssemblyReport
                    )
                }
            }
        }
    }
}
