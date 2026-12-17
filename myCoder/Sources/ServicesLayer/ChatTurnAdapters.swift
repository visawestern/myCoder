import Foundation

import MyCoderCore

/// Состояние одного хода между движком, гейтом одобрений и исполнителем.
/// Живёт в ссылке: замыкания движка escaping, а вью — структура.
@MainActor
package final class DirectTurnEngineState {
    package var timelineParts: [MessagePartContent] = []
    package var activeModel: String
    package var repeatCache = ToolCallRepeatCache()
    /// Отпечатки вызовов, уже одобренных пользователем в этом ходе.
    package var approvedCalls: Set<String> = []
    /// Из них разрешённые именно на красной карточке разрушительной команды.
    package var destructiveApproved: Set<String> = []
    /// Вызовы без результата (для честной пометки при отмене).
    package var startedCalls: [String: String] = [:]
    package var finishedCalls: Set<String> = []
    package var finalText = ""
    package var finalUsage: UsageCapture?
    package var allRawEvents: [String] = []
    package var reasoningChunks: [String] = []
    package var reasoningStartedAt: Date?
    /// id фоновых задач, чей результат уже попал в чат.
    package var reportedBackgroundIDs: Set<String> = []
    /// Живая карточка вызова: когда появилась и последний залогированный размер.
    package var cardStartedAt: Date?
    package var lastCardLoggedKB = 0
    /// Последняя служебная строка (дедуп заметок в сообщении).
    package var lastNotice: String?

    package init(activeModel: String) {
        self.activeModel = activeModel
    }

    /// - Input: вызов инструмента.
    /// - Output: стабильный отпечаток имени и аргументов.
    /// - What: согласует решение гейта с исполнением (какой вызов одобрен).
    /// - Dependencies: нет.
    package static func fingerprint(_ call: WebToolCall) -> String {
        // Структурное кодирование вместо склейки строками: значения с "&"/"="
        // не должны давать тот же отпечаток, что и другой набор аргументов
        // (одобренный вызов иначе снял бы гейт с другого).
        let pairs = call.arguments.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        guard let data = try? JSONSerialization.data(withJSONObject: [call.name, pairs]) else {
            return call.name
        }
        return data.base64EncodedString()
    }
}

/// Транспорт прямого цикла для `TurnEngine`: оборачивает
/// `streamDirectChatRotating` (ротация моделей, повторы, часы тишины,
/// нативные tools) в события движка.
@MainActor
package final class ChatTurnTransport: ChatTransport {
    private let send: @MainActor
        (TurnRequest, @escaping @MainActor (DirectChatStreamUpdate) -> Void) async throws -> DirectChatResult

    package init(send: @escaping @MainActor
        (TurnRequest, @escaping @MainActor (DirectChatStreamUpdate) -> Void) async throws -> DirectChatResult) {
        self.send = send
    }

    /// - Input: запрос шага от движка.
    /// - Output: поток событий транспорта.
    /// - What: стримит один раунд, отдавая накопленный текст, reasoning
    ///   порциями, usage, затем вызовы (нативные и текстовые) и финал.
    /// - Dependencies: `send`, `WebToolProtocolEmulator`,
    ///   `StreamContinuationLogic`.
    package nonisolated func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    var lastReasoning = 0
                    let result = try await self.send(request) { update in
                        continuation.yield(.text(update.content))
                        if update.reasoning.count > lastReasoning {
                            continuation.yield(.reasoning(
                                String(update.reasoning.dropFirst(lastReasoning))))
                            lastReasoning = update.reasoning.count
                        }
                        if let usage = update.usage { continuation.yield(.usage(usage)) }
                    }
                    for call in result.toolCalls { continuation.yield(.toolCall(call)) }
                    if !StreamContinuationLogic.isCutByOutputLimit(finishReason: result.finishReason) {
                        for call in WebToolProtocolEmulator.parseToolCalls(from: result.content) {
                            let args = (try? JSONSerialization.data(withJSONObject: call.arguments))
                                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                            continuation.yield(.toolCall(NativeToolCall(
                                id: UUID().uuidString, name: call.name, arguments: args)))
                        }
                    }
                    if let usage = result.usage { continuation.yield(.usage(usage)) }
                    continuation.yield(.finish(reason: result.finishReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Исполнитель инструментов прямого хода поверх `ProjectWebToolExecutor`.
package struct ChatTurnToolExecutor: TurnToolExecuting {
    package let executeCall: (WebToolCall) async -> String

    package init(executeCall: @escaping (WebToolCall) async -> String) {
        self.executeCall = executeCall
    }

    /// - Input: вызов инструмента.
    /// - Output: результат исполнения.
    /// - What: проксирует замыкание вью.
    /// - Dependencies: `executeCall`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeCall(call)
    }
}

/// Гейт одобрений прямого хода: карточки в чате и plan-политика.
package struct ChatTurnApprovalGate: TurnApprovalGate {
    /// Вызов и признак «ход уже читал внешний источник» (книга, п. 8.2).
    package let approveCall: (WebToolCall, Bool) async -> TurnApprovalVerdict

    package init(approveCall: @escaping (WebToolCall, Bool) async -> TurnApprovalVerdict) {
        self.approveCall = approveCall
    }

    /// - Input: имя инструмента и аргументы.
    /// - Output: вердикт с причиной для модели.
    /// - What: собирает вызов и делегирует решению вью (обычный путь).
    /// - Dependencies: `approveCall`.
    package func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), false)
    }

    /// - Input: имя мутирующего инструмента, аргументы, внешний источник.
    /// - Output: вердикт пользователя.
    /// - What: после внешнего чтения карточка обязательна (requiresUserVerdict).
    /// - Dependencies: `approveCall`.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), true)
    }
}

