import Foundation

import MyCoderCore

/// Состояние одного хода между движком, гейтом одобрений и исполнителем.
/// Живёт в ссылке: замыкания движка escaping, а вью — структура.
@MainActor
package final class DirectTurnEngineState {
    package var timelineParts: [MessagePartContent] = []
    package var repeatCache = ToolCallRepeatCache()
    /// Отпечатки вызовов, уже одобренных пользователем в этом ходе.
    package var approvedCalls: Set<String> = []
    /// Из них разрешённые именно на красной карточке разрушительной команды.
    package var destructiveApproved: Set<String> = []
    /// Exact, attempt-local display receipts; only the presentation reducer
    /// may correlate starts/results or settle pending tool rows.
    var pendingDisplayTools: [Data: String] = [:]
    var completedDisplayToolIDs: Set<Data> = []
    var ambiguousDisplayToolIDs: Set<Data> = []
    package var finalText = ""
    package var finalUsage: UsageCapture?
    package var allRawEvents: [String] = []
    package var reasoningChunks: [String] = []
    package var reasoningStartedAt: Date?
    /// Exact body installed by the host, invalidated on the first true provider text.
    package var installedWaitingBody: String?
    /// id фоновых задач, чей результат уже попал в чат.
    package var reportedBackgroundIDs: Set<String> = []
    /// Последняя служебная строка (дедуп заметок в сообщении).
    package var lastNotice: String?

    package init() {}

    /// - Input: вызов инструмента.
    /// - Output: стабильный отпечаток имени и аргументов.
    /// - What: согласует решение гейта с исполнением (какой вызов одобрен).
    /// - Dependencies: нет.
    nonisolated package static func fingerprint(_ call: WebToolCall) -> String {
        // Структурное кодирование вместо склейки строками: значения с "&"/"="
        // не должны давать тот же отпечаток, что и другой набор аргументов
        // (одобренный вызов иначе снял бы гейт с другого).
        let pairs = call.arguments.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        guard let data = try? JSONSerialization.data(withJSONObject: [call.name, pairs]) else {
            return call.name
        }
        // Identical displayed text from the legacy route must not approve
        // a different typed wire value after a transport change.
        let prefix = call.nativeMCPArguments == nil ? "" : "native-mcp:"
        return prefix + data.base64EncodedString()
    }
}

/// Исполнитель инструментов прямого хода поверх `ProjectWebToolExecutor`.
package struct ChatTurnToolExecutor: TurnToolExecuting, Sendable {
    /// Runtime keeps per-turn state on MainActor; the engine sends only an immutable callback.
    package let executeCall: @Sendable (WebToolCall) async -> String
    private let scopedSource: (@Sendable (WebToolCall) async -> String?)?
    private let typedExecution: (@Sendable (WebToolCall) async -> TurnToolExecution)?
    /// Корень проекта хода: чтение за ним — внешний источник (книга, п. 8.2).
    /// Пустой — граница неизвестна, внешними считаются только веб и MCP.
    package let projectRoot: String

    /// - Input: корень проекта хода (пустой — без границы) и замыкание
    ///   исполнения.
    /// - Output: адаптер исполнителя для `TurnEngine`.
    /// - What: хранит корень и замыкание.
    /// - Dependencies: нет.
    package init(projectRoot: String = "", executeCall: @escaping @Sendable (WebToolCall) async -> String) {
        self.projectRoot = projectRoot
        self.executeCall = executeCall
        self.typedExecution = nil
        self.scopedSource = nil
    }

    /// - Input: project root and host-typed local execution closure.
    /// - Output: existing adapter with optional repeat-block evidence.
    /// - What: bridges the same executor, retaining the old string compatibility path.
    /// - Dependencies: TurnToolExecution.
    package init(projectRoot: String, scopedSource: (@Sendable (WebToolCall) async -> String?)? = nil,
                 executeOutcome: @escaping @Sendable (WebToolCall) async -> TurnToolExecution) {
        self.projectRoot = projectRoot
        self.scopedSource = scopedSource
        self.typedExecution = executeOutcome
        self.executeCall = { call in await executeOutcome(call).text }
    }

    /// - Input: actual tool call.
    /// - Output: host-typed result or compatibility ordinary result.
    /// - What: does not infer a loop from tool result text.
    /// - Dependencies: typedExecution, executeCall.
    package func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution {
        if let typedExecution { return await typedExecution(call) }
        return TurnToolExecution(text: await executeCall(call))
    }

    /// - Input: вызов инструмента.
    /// - Output: результат исполнения.
    /// - What: проксирует замыкание вью.
    /// - Dependencies: `executeCall`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeCall(call)
    }

    /// - Input: вызов инструмента.
    /// - Output: метка внешнего источника или nil.
    /// - What: веб, браузер, поиск, MCP и чтение файла вне `projectRoot`
    ///   заражают ход (книга, п. 8.2); чтение внутри проекта — нет.
    /// - Dependencies: `UntrustedToolOutput.source`.
    package func externalSource(of call: WebToolCall) async -> String? {
        if let scopedSource { return await scopedSource(call) }
        return UntrustedToolOutput.source(for: call, projectRoot: projectRoot)
    }
}

/// Гейт одобрений прямого хода: карточки в чате и plan-политика.
package struct ChatTurnApprovalGate: TurnApprovalGate, Sendable {
    /// Вызов и признак «ход уже читал внешний источник» (книга, п. 8.2).
    package let approveCall: @Sendable (WebToolCall, Bool) async -> TurnApprovalVerdict
    private let scopedApproval: (@Sendable (WebToolCall, Bool, Bool) async -> TurnApprovalVerdict)?

    package init(approveCall: @escaping @Sendable (WebToolCall, Bool) async -> TurnApprovalVerdict) {
        self.approveCall = approveCall
        self.scopedApproval = nil
    }

    /// - Input: approval callback that can distinguish a new external read in this batch.
    /// - Output: a gate retaining the existing two-argument API.
    /// - What: never reinterpret an unexecuted external neighbor as earlier reviewed output.
    /// - Dependencies: TurnApprovalGate.
    package init(scopedApproval: @escaping @Sendable (WebToolCall, Bool, Bool) async -> TurnApprovalVerdict) {
        self.approveCall = { call, external in await scopedApproval(call, external, false) }
        self.scopedApproval = scopedApproval
    }

    /// - Input: имя инструмента и аргументы.
    /// - Output: вердикт с причиной для модели.
    /// - What: собирает вызов и делегирует решению вью (обычный путь).
    /// - Dependencies: `approveCall`.
    package func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        await approve(WebToolCall(name: tool, arguments: arguments))
    }

    /// - Input: the actual call with its argument representation.
    /// - Output: the verdict recorded by the local runtime.
    /// - What: does not strip native MCP arguments from the approval identity.
    /// - Dependencies: approveCall.
    package func approve(_ call: WebToolCall) async -> TurnApprovalVerdict {
        await approveCall(call, false)
    }

    /// - Input: имя мутирующего инструмента, аргументы, внешний источник.
    /// - Output: вердикт пользователя.
    /// - What: после внешнего чтения карточка обязательна (requiresUserVerdict).
    /// - Dependencies: `approveCall`.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        await approveAfterExternalRead(WebToolCall(name: tool, arguments: arguments), source: source)
    }

    /// - Input: the actual call and first external source.
    /// - Output: the verdict recorded by the local runtime.
    /// - What: preserves typed identity and still requires post-read approval.
    /// - Dependencies: approveCall.
    package func approveAfterExternalRead(_ call: WebToolCall, source: String) async -> TurnApprovalVerdict {
        await approveCall(call, true)
    }

    /// - Input: the original external-read gate plus an actual same-batch external neighbor.
    /// - Output: the scoped or unchanged legacy approval verdict.
    /// - What: keep fresh unknown external reads distinct from earlier assessed output.
    /// - Dependencies: scopedApproval.
    package func approveAfterExternalRead(_ call: WebToolCall, source: String,
                                          pendingExternalReadInBatch: Bool) async -> TurnApprovalVerdict {
        if let scopedApproval { return await scopedApproval(call, true, pendingExternalReadInBatch) }
        return await approveCall(call, true)
    }
}

/// Ремонт текстовых вызовов прямого хода: внутренняя модель, затем роль
/// «Tool calls» со строками консоли (книга, п. 2.1, 2.4).
package struct ChatTurnToolCallRepairer: TurnToolCallRepairing {
    private let onTurnStarted: () async -> Void
    package let repairCall: (String, String?, [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)

    /// - Input: замыкание ремонта вью.
    /// - Output: адаптер для движка.
    /// - What: хранит замыкание.
    /// - Dependencies: нет.
    package init(
        onTurnStarted: @escaping () async -> Void = {},
        repairCall: @escaping (String, String?, [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)
    ) {
        self.onTurnStarted = onTurnStarted
        self.repairCall = repairCall
    }

    /// - Input: none; the first transport stream was obtained.
    /// - Output: none.
    /// - What: records the eligible started turn if this adapter tracks incidence.
    /// - Dependencies: onTurnStarted.
    package func turnStarted() async { await onTurnStarted() }

    /// - Input: ответ модели, причина конца, переписка хода.
    /// - Output: вызовы ремонта и признак таймаута.
    /// - What: проксирует результат ремонта в движок.
    /// - Dependencies: `repairCall`.
    package func repair(response: String, finishReason: String?,
                        conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool) {
        await repairCall(response, finishReason, conversation)
    }
}
