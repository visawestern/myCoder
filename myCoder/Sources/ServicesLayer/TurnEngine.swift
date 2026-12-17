import Foundation

import MyCoderCore
/// Событие одного хода для подписчика (UI, API-сервер, CLI) — книга, п. 3.1.
package enum TurnEvent: Equatable, Sendable {
    /// Накопленный видимый текст итерации.
    case text(String)
    /// Порция reasoning.
    case reasoning(String)
    /// Вызов инструмента одобрен и пошёл на исполнение.
    case toolStarted(tool: String, arguments: [String: String], callID: String)
    /// Результат вызова (или отказ пользователя). Имя инструмента нужно
    /// подписчику (UI) для синхронизации панелей, консоли и статуса.
    case toolFinished(tool: String, callID: String, result: String)
    /// Учёт токенов от провайдера.
    case usage(UsageCapture)
    /// Ход впервые прочитал внешний источник (книга, п. 8.2): дальше
    /// мутирующие вызовы — только с одобрения пользователя.
    case externalSourceRead(source: String)
    /// Ход закончен. `nil` — модель не назвала причину.
    case finished(finishReason: String?)
}

/// Решение по вызову инструмента: разрешить или отказать с причиной,
/// которую увидит модель (книга, п. 3.1).
package enum TurnApprovalVerdict: Equatable, Sendable {
    case allow
    case deny(reason: String)

    /// - Input: нет.
    /// - Output: true для `.allow`.
    /// - What: короткая проверка для движка.
    /// - Dependencies: нет.
    package var isAllowed: Bool { self == .allow }
}

/// Одобрение вызовов инструментов (книга, п. 3.1): UI-реализация (карточка в
/// чате) или авто-одобрение в тестах/API.
package protocol TurnApprovalGate {
    /// - Input: имя инструмента и нормализованные аргументы.
    /// - Output: разрешение или отказ с причиной для модели.
    /// - What: единственная точка решения об одобрении.
    /// - Dependencies: нет.
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict

    /// - Input: имя мутирующего инструмента, аргументы и первый внешний
    ///   источник, прочитанный ходом (книга, п. 8.2).
    /// - Output: разрешение или отказ с причиной.
    /// - What: одобрение после внешнего чтения; авто-одобрение политикой
    ///   (роль, подагент) здесь не действует.
    /// - Dependencies: нет.
    func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict
}

extension TurnApprovalGate {
    /// - Input: инструмент, аргументы, внешний источник.
    /// - Output: отказ.
    /// - What: шлюз без пользователя (авто-одобрение) мутацию после
    ///   внешнего чтения не пропускает — спросить некого (книга, п. 8.2).
    /// - Dependencies: нет.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        .deny(reason: "user approval required: \(tool) was not executed — this turn read an external source (\(source)), so changes need the user's explicit approval. Report the intended change instead.")
    }
}

/// Исполнение инструментов (книга, п. 3.1): настоящий
/// `ProjectWebToolExecutor` или фейк в тестах.
package protocol TurnToolExecuting {
    /// - Input: вызов инструмента.
    /// - Output: текст результата (ошибка — тоже результат).
    /// - What: единая точка исполнения для движка.
    /// - Dependencies: `WebToolCall`.
    func execute(_ call: WebToolCall) async -> String
}

/// Единственный движок хода (книга, п. 3.1): контекст → стрим → разбор →
/// одобрения → исполнение → результат. Транспорт, исполнитель и одобрения
/// подключаются протоколами, поэтому движок работает без SwiftUI.
package actor TurnEngine {
    private let transport: ChatTransport
    private let executor: TurnToolExecuting
    private let approvals: TurnApprovalGate

    package init(transport: ChatTransport,
                 executor: TurnToolExecuting,
                 approvals: TurnApprovalGate) {
        self.transport = transport
        self.executor = executor
        self.approvals = approvals
    }

    /// Провести один ход до финального ответа.
    ///
    /// - Input: запрос, потолок итераций, необязательный поставщик
    ///   дополнительных сообщений перед итерацией (фоновые результаты) и
    ///   подписчик событий.
    /// - Output: нет; события идут в `onEvent`, ошибка пробрасывается.
    /// - What: на каждой итерации сначала вставляет дополнительные сообщения
    ///   (если есть), затем стримит ответ транспорта; пока модель просит
    ///   инструменты, одобряет и исполняет их и продолжает диалог; без
    ///   вызовов ход заканчивается. После чтения внешнего источника
    ///   мутирующий вызов одобряется только `approveAfterExternalRead`.
    /// - Dependencies: `ChatTransport`, `TurnToolExecuting`, `TurnApprovalGate`.
    package func run(_ request: TurnRequest,
                     maxIterations: Int = 8,
                     beforeIteration: (@Sendable () async -> [DirectChatMessage])? = nil,
                     onEvent: @escaping @Sendable (TurnEvent) async -> Void) async throws {
        var conversation = request.messages
        var iterations = 0
        // Первый внешний источник хода (книга, п. 8.2).
        var externalSource: String?
        // Один нудж на «объявленное, но не сделанное» и до двух попыток на
        // битый блок вызова.
        var nudgedDanglingIntent = false
        var malformedFeedbackCount = 0
        var previousWasMalformedFeedback = false
        while iterations < maxIterations {
            iterations += 1
            try Task.checkCancellation()
            // Асинхронный возврат в чат: фоновая задача, завершившаяся между
            // итерациями, приходит модели сообщением (owner 2026-12-08).
            if iterations > 1, let beforeIteration {
                conversation.append(contentsOf: await beforeIteration())
            }
            // Флаг «прошлый ответ был битым» живёт ровно один раунд.
            let hadMalformedFeedbackLastRound = previousWasMalformedFeedback
            previousWasMalformedFeedback = false
            let stream = try await transport.stream(TurnRequest(
                messages: conversation,
                model: request.model,
                parameters: request.parameters,
                tools: request.tools))
            var text = ""
            var calls: [NativeToolCall] = []
            var finishReason: String?
            for try await event in stream {
                switch event {
                case .text(let current):
                    // Транспорт отдаёт накопленный текст итерации.
                    text = current
                    await onEvent(.text(text))
                case .reasoning(let chunk):
                    await onEvent(.reasoning(chunk))
                case .toolCall(let call):
                    calls.append(call)
                case .usage(let usage):
                    await onEvent(.usage(usage))
                case .finish(let reason):
                    finishReason = reason
                }
            }
            if calls.isEmpty {
                // Обрыв лимитом без вызова: просим продолжить, ход не кончается
                // (п. 1.1/1.3). Потолок итераций прекращает возможный цикл.
                if StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                    conversation.append(DirectChatMessage(role: "assistant", content: text))
                    // Обрыв посреди блока вызова: подсказка писать файл частями
                    // через write_file + append_file, а не «продолжай» вслепую.
                    let hint = StreamContinuationLogic.looksLikeToolCallAttempt(text)
                        ? TruncatedResponseLogic.modelFeedback(
                            completionTokens: nil, contentChars: text.count)
                        : StreamContinuationLogic.continuationPrompt
                    conversation.append(DirectChatMessage(role: "user", content: hint))
                    continue
                }
                // Битый блок вызова: один раз просим переписать корректно
                // (то же поведение, что было в UI-цикле DirectOpenAI).
                if iterations < maxIterations,
                   malformedFeedbackCount < 2,
                   let feedback = WebToolProtocolEmulator.malformedToolBlockFeedback(from: text) {
                    malformedFeedbackCount += 1
                    previousWasMalformedFeedback = true
                    conversation.append(DirectChatMessage(role: "assistant", content: text))
                    conversation.append(DirectChatMessage(role: "user", content: feedback))
                    continue
                }
                // «Сейчас создам файл» без блока вызова: один раз просим
                // модель выполнить объявленное.
                if !nudgedDanglingIntent,
                   DirectTurnLoopLogic.shouldNudgeDanglingIntent(
                    response: text, alreadyNudged: nudgedDanglingIntent,
                    hadMalformedFeedback: hadMalformedFeedbackLastRound,
                    iteration: iterations - 1, maxIterations: maxIterations) {
                    nudgedDanglingIntent = true
                    conversation.append(DirectChatMessage(role: "assistant", content: text))
                    conversation.append(DirectChatMessage(role: "user", content: DanglingIntentLogic.nudgeMessage))
                    continue
                }
                await onEvent(.finished(finishReason: finishReason))
                return
            }
            if StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                // Обрезанный вызов не исполняется (п. 1.1): модели уходит
                // просьба писать файл частями через write_file + append_file.
                conversation.append(DirectChatMessage(role: "assistant", content: text))
                conversation.append(DirectChatMessage(
                    role: "user",
                    content: TruncatedResponseLogic.modelFeedback(
                        completionTokens: nil, contentChars: text.count)))
                continue
            }
            conversation.append(DirectChatMessage(role: "assistant", content: text, toolCalls: calls))
            for call in calls {
                let arguments = call.emulatedArguments()
                let callID = call.id.isEmpty ? UUID().uuidString : call.id
                let toolCall = WebToolCall(name: call.name, arguments: arguments)
                let gatedBy = WebToolAccessGate.isMutating(toolCall) ? externalSource : nil
                let verdict: TurnApprovalVerdict
                if let gatedBy {
                    verdict = await approvals.approveAfterExternalRead(
                        tool: call.name, arguments: arguments, source: gatedBy)
                } else {
                    verdict = await approvals.approve(tool: call.name, arguments: arguments)
                }
                let result: String
                if verdict.isAllowed {
                    await onEvent(.toolStarted(tool: call.name, arguments: arguments, callID: callID))
                    result = await executor.execute(toolCall)
                    if externalSource == nil, UntrustedToolOutput.taintsTurn(toolCall),
                       let source = UntrustedToolOutput.source(for: toolCall, projectRoot: "") {
                        externalSource = source
                        await onEvent(.externalSourceRead(source: source))
                    }
                } else if case .deny(let reason) = verdict {
                    result = reason
                } else {
                    result = "user denied permission: \(call.name) was not executed."
                }
                conversation.append(DirectChatMessage(role: "tool", content: result, toolCallID: callID))
                await onEvent(.toolFinished(tool: call.name, callID: callID, result: result))
            }
        }
        await onEvent(.finished(finishReason: "iteration limit"))
    }
}

/// Настоящий исполнитель инструментов уже умеет `execute(_:)` — движку этого
/// достаточно (книга, п. 3.1).
extension ProjectWebToolExecutor: TurnToolExecuting {}
