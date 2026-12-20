import Foundation

import MyCoderCore
/// Событие одного хода для подписчика (UI, API-сервер, CLI) — книга, п. 3.1.
package enum TurnEvent: Equatable, Sendable {
    case requestStarted
    case retryWaiting(attempt: Int?, until: Date)
    /// Накопленный видимый текст итерации.
    case text(String)
    /// Временное представление аргументов. Событие не запускает инструмент.
    case toolProgress([StreamingToolCard])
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
    /// Служебная строка транспорта (повтор, смена модели, обрыв).
    case notice(String)
    /// Строка только в консоль (диагностика стрима).
    case console(String)
    /// Сырые ответы провайдера (кнопка «Сырой ответ»).
    case rawEvents([String])
    /// Ответ много раз оборван лимитом вывода: пора показать карточку
    /// «поднять лимит?» (книга, п. 1.1).
    case outputLimitWarning
    /// Ход закончен. `nil` — модель не назвала причину.
    case finished(finishReason: String?)
}

/// Решение по вызову инструмента: разрешить или отказать с причиной,
/// которую увидит модель (книга, п. 3.1).
package enum TurnApprovalVerdict: Equatable, Sendable {
    case allow
    case deny(reason: String)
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

    /// - Input: вызов инструмента.
    /// - Output: true, если его можно исполнять одновременно с соседними.
    /// - What: по умолчанию нет (безопасно); прямой исполнитель разрешает
    ///   только независимые чтения.
    /// - Dependencies: нет.
    func canRunInParallel(_ call: WebToolCall) async -> Bool

    /// - Input: вызов инструмента.
    /// - Output: метка внешнего источника, если вывод вызова — недоверенные
    ///   данные (книга, п. 8.2); nil — вывод доверенный.
    /// - What: решает, «заражает» ли вызов ход: после такого чтения
    ///   мутирующие вызовы идут только через `approveAfterExternalRead`.
    /// - Dependencies: нет.
    func externalSource(of call: WebToolCall) async -> String?
}

extension TurnToolExecuting {
    /// - Input: вызов.
    /// - Output: false по умолчанию.
    /// - What: консервативно исполняем последовательно, если исполнитель не
    ///   доказал, что вызов независим.
    /// - Dependencies: нет.
    package func canRunInParallel(_ call: WebToolCall) async -> Bool { false }

    /// - Input: вызов.
    /// - Output: метка сетевого источника или MCP; nil для остальных.
    /// - What: исполнитель без корня проекта не знает его границу — внешними
    ///   считает только веб, браузер, поиск и MCP. Исполнитель проекта
    ///   добавляет чтение файлов вне корня.
    /// - Dependencies: `UntrustedToolOutput.source`.
    package func externalSource(of call: WebToolCall) async -> String? {
        UntrustedToolOutput.source(for: call, projectRoot: "")
    }
}

/// Ремонт текстового вызова инструмента (книга, п. 2.1, 2.4): внутренняя
/// модель или роль «Tool calls» превращает битый блок или объявленное
/// действие в настоящий вызов. Только для текстового протокола.
package protocol TurnToolCallRepairing {
    /// - Input: текст ответа модели, причина конца и переписка хода.
    /// - Output: вызовы ремонта и признак таймаута, если результата нет.
    /// - What: единственная точка ремонта для движка.
    /// - Dependencies: нет.
    func repair(response: String, finishReason: String?,
                conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)
}

/// Единственный движок хода (книга, п. 3.1): контекст → стрим → разбор →
/// одобрения → исполнение → результат. Транспорт, исполнитель и одобрения
/// подключаются протоколами, поэтому движок работает без SwiftUI.
package actor TurnEngine {
    /// Presentation receipt only. A normal return can also mean a limit, a partial call, or no answer.
    package enum Completion: Equatable, Sendable {
        case finalAnswer
        case noFinalAnswer
    }

    private let transport: ChatTransport
    private let executor: TurnToolExecuting
    private let approvals: TurnApprovalGate
    private let repairer: TurnToolCallRepairing?
    private let clock: @Sendable () -> Date

    /// - Input: транспорт, исполнитель, одобрения, необязательный ремонт
    ///   текстовых вызовов и часы (в тестах — виртуальные).
    /// - Output: движок хода.
    /// - What: хранит зависимости; без ремонта битый текстовый блок получает
    ///   только просьбу переписать вызов.
    /// - Dependencies: нет.
    package init(transport: ChatTransport,
                 executor: TurnToolExecuting,
                 approvals: TurnApprovalGate,
                 repairer: TurnToolCallRepairing? = nil,
                 now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.executor = executor
        self.approvals = approvals
        self.repairer = repairer
        self.clock = now
    }

    /// Провести один ход до финального ответа.
    ///
    /// - Input: запрос, потолок итераций, необязательный поставщик
    ///   дополнительных сообщений перед итерацией (фоновые результаты) и
    ///   подписчик событий.
    /// - Output: факт финального ответа; события идут в `onEvent`, ошибка пробрасывается.
    /// - What: на каждой итерации сначала вставляет дополнительные сообщения
    ///   (если есть), затем стримит ответ транспорта; пока модель просит
    ///   инструменты, одобряет и исполняет их и продолжает диалог; без
    ///   вызовов ход заканчивается. После чтения внешнего источника
    ///   мутирующий вызов одобряется только `approveAfterExternalRead`.
    /// - Dependencies: `ChatTransport`, `TurnToolExecuting`, `TurnApprovalGate`.
    @discardableResult
    package func run(_ request: TurnRequest,
                     maxIterations: Int = 8,
                     beforeIteration: (@Sendable () async -> [DirectChatMessage])? = nil,
                     onEvent: @escaping @Sendable (TurnEvent) async -> Void) async throws -> Completion {
        // Время хода по этапам (п. 2.4): строка на каждый этап и итог, в
        // том числе когда ход прерван ошибкой или «Стоп».
        // Итог идёт прямо перед `.finished`, чтобы конец хода оставался
        // последним событием для подписчика.
        let timeline = TurnTimeline(now: clock)
        let relay: @Sendable (TurnEvent) async -> Void = { event in
            if case .finished = event {
                await onEvent(.console(timeline.summary(outcome: "завершён")))
            }
            await onEvent(event)
        }
        do {
            return try await runLoop(request, maxIterations: maxIterations, beforeIteration: beforeIteration,
                                     timeline: timeline, onEvent: relay)
        } catch {
            await onEvent(.console(timeline.summary(outcome: "прерван")))
            throw error
        }
    }

    /// Цикл хода; `run` оборачивает его итоговой строкой времени.
    ///
    /// - Input: как у `run`, плюс таймлайн хода.
    /// - Output: факт финального ответа; события идут в `onEvent`, ошибка пробрасывается.
    /// - What: этапы фона, модели, ремонта, одобрения и инструментов
    ///   отмечаются строками консоли с длительностью.
    /// - Dependencies: `ChatTransport`, `TurnToolExecuting`, `TurnApprovalGate`, `TurnTimeline`.
    private func runLoop(_ request: TurnRequest,
                         maxIterations: Int,
                         beforeIteration: (@Sendable () async -> [DirectChatMessage])?,
                         timeline: TurnTimeline,
                         onEvent: @escaping @Sendable (TurnEvent) async -> Void) async throws -> Completion {
        var conversation = request.messages
        var tools = request.tools
        var messageStyle = request.toolMessageStyle
        var iterations = 0
        // Первый внешний источник хода (книга, п. 8.2).
        var externalSource: String?
        // Один нудж на «объявленное, но не сделанное» и до двух попыток на
        // битый блок вызова.
        var nudgedDanglingIntent = false
        var nudgedRepairTimeout = false
        var malformedFeedbackCount = 0
        var previousWasMalformedFeedback = false
        // Сколько раз подряд ответ обрывался лимитом: карточка после двух
        // (OutputLimitWarningLogic), счётчик сбрасывается нормальным финишем.
        var truncationCount = 0
        var hasLiveCards = false
        while iterations < maxIterations {
            iterations += 1
            try Task.checkCancellation()
            // Асинхронный возврат в чат: фоновая задача, завершившаяся между
            // итерациями, приходит модели сообщением (owner 2026-12-08).
            if iterations > 1, let beforeIteration {
                let begin = timeline.begin(.background)
                conversation.append(contentsOf: await beforeIteration())
                await onEvent(.console(timeline.finish(.background, since: begin, step: iterations)))
            }
            // Флаг «прошлый ответ был битым» живёт ровно один раунд.
            let hadMalformedFeedbackLastRound = previousWasMalformedFeedback
            previousWasMalformedFeedback = false
            let modelBegin = timeline.begin(.model)
            let stream = try await transport.stream(TurnRequest(
                messages: conversation,
                model: request.model,
                parameters: request.parameters,
                tools: tools, toolMessageStyle: messageStyle))
            var text = ""
            var calls: [NativeToolCall] = []
            var sawTransportFinish = false
            var finishReason: String?
            if hasLiveCards {
                await onEvent(.toolProgress([]))
                hasLiveCards = false
            }
            for try await event in stream {
                switch event {
                case .requestStarted:
                    await onEvent(.requestStarted)
                case .retryWaiting(let attempt, let until):
                    await onEvent(.retryWaiting(attempt: attempt, until: until))
                case .text(let current):
                    // Транспорт отдаёт накопленный текст итерации.
                    text = current
                    await onEvent(.text(text))
                case .toolProgress(let cards):
                    hasLiveCards = !cards.isEmpty
                    await onEvent(.toolProgress(cards))
                case .reasoning(let chunk):
                    await onEvent(.reasoning(chunk))
                case .toolCall(let call):
                    calls.append(call)
                case .textToolFallback:
                    tools = nil
                    messageStyle = .text
                    conversation = TransportToolCalls.textHistory(conversation)
                case .usage(let usage):
                    await onEvent(.usage(usage))
                case .finish(let reason):
                    sawTransportFinish = true
                    finishReason = reason
                case .notice(let text):
                    await onEvent(.notice(text))
                case .console(let line):
                    await onEvent(.console(line))
                case .outputLimitWarning:
                    await onEvent(.outputLimitWarning)
                case .rawEvents(let events):
                    await onEvent(.rawEvents(events))
                }
            }
            try Task.checkCancellation()
            let hasUnresolvedToolProgress = hasLiveCards
            await onEvent(.console(timeline.finish(.model, since: modelBegin, step: iterations)))
            if hasLiveCards && !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                await onEvent(.toolProgress([]))
                hasLiveCards = false
            }
            // У старого прокси [DONE] приходит даже посреди объекта. Отклоняем
            // всю группу до одобрения, чтобы переиздание не повторило часть действий.
            if !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason),
               calls.contains(where: IncompleteToolCallLogic.hasInvalidArguments)
                || (finishReason == nil && IncompleteToolCallLogic.hasUnclosedObject(in: text)) {
                await onEvent(.console("Incomplete tool JSON. No calls executed."))
                guard iterations < maxIterations, malformedFeedbackCount < 2 else {
                    await onEvent(.finished(finishReason: "incomplete tool JSON"))
                    return .noFinalAnswer
                }
                malformedFeedbackCount += 1
                previousWasMalformedFeedback = true
                if !text.isEmpty {
                    conversation.append(DirectChatMessage(role: "assistant", content: text))
                }
                conversation.append(DirectChatMessage(
                    role: "user",
                    content: "Your tool call JSON was incomplete. Nothing was executed. Re-emit the COMPLETE call with valid arguments."))
                continue
            }
            // Ремонт только для текстового протокола (п. 2.1): в нативном ходе
            // вызовы приходят структурой, и проза ответа протоколом не
            // считается. Ответ, оборванный лимитом, не ремонтируется (п. 2.4).
            var repairTimedOut = false
            if calls.isEmpty, tools == nil, let repairer,
               !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                let begin = timeline.begin(.repair)
                let repair = await repairer.repair(response: text, finishReason: finishReason,
                                                   conversation: conversation)
                repairTimedOut = repair.timedOut && repair.calls.isEmpty
                if repairTimedOut { try Task.checkCancellation() }
                calls = repair.calls.map { call in
                    NativeToolCall(id: UUID().uuidString, name: call.name,
                                   arguments: NativeToolCall.jsonArguments(call.arguments))
                }
                await onEvent(.console(timeline.finish(.repair, since: begin, step: iterations)))
            }
            if calls.isEmpty {
                // Обрыв лимитом без вызова: просим продолжить, ход не кончается
                // (п. 1.1/1.3). Потолок итераций прекращает возможный цикл.
                if StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                    truncationCount = OutputLimitWarningLogic.nextCount(
                        finishReason: finishReason, previous: truncationCount)
                    if OutputLimitWarningLogic.shouldShowCard(count: truncationCount) {
                        // Дальше не продолжаем молча: карточка «поднять лимит?».
                        truncationCount = 0
                        await onEvent(.outputLimitWarning)
                        await onEvent(.finished(finishReason: finishReason))
                        return .noFinalAnswer
                    }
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
                // Точная диагностика блока важнее общей подсказки при таймауте.
                // Таймаут даёт не больше одного повтора в общем бюджете подсказок.
                if iterations < maxIterations, malformedFeedbackCount < 2 {
                    let malformed = WebToolProtocolEmulator.malformedToolBlockFeedback(from: text)
                    if let feedback = ToolCallRepairTrace.continuationHint(
                        repairTimedOut: repairTimedOut && !nudgedRepairTimeout, malformedFeedback: malformed
                    ) {
                        nudgedRepairTimeout = nudgedRepairTimeout || repairTimedOut
                        malformedFeedbackCount += 1
                        previousWasMalformedFeedback = true
                        conversation.append(DirectChatMessage(role: "assistant", content: text))
                        conversation.append(DirectChatMessage(role: "user", content: feedback))
                        continue
                    }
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
                truncationCount = 0
                await onEvent(.finished(finishReason: finishReason))
                return Self.answerCompletion(text: text, sawTransportFinish: sawTransportFinish,
                                             finishReason: finishReason,
                                             hasUnresolvedToolProgress: hasUnresolvedToolProgress)
            }
            if StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                truncationCount = OutputLimitWarningLogic.nextCount(
                    finishReason: finishReason, previous: truncationCount)
                if OutputLimitWarningLogic.shouldShowCard(count: truncationCount) {
                    truncationCount = 0
                    await onEvent(.outputLimitWarning)
                    await onEvent(.finished(finishReason: finishReason))
                    return .noFinalAnswer
                }
                // Обрезанный вызов не исполняется (п. 1.1): модели уходит
                // просьба писать файл частями через write_file + append_file.
                conversation.append(DirectChatMessage(role: "assistant", content: text))
                conversation.append(DirectChatMessage(
                    role: "user",
                    content: TruncatedResponseLogic.modelFeedback(
                        completionTokens: nil, contentChars: text.count)))
                continue
            }
            // Лимит шагов: вызовы уже не исполняются, их результат не вернётся
            // модели. Показываем их как начатые (UI пометит лимитом).
            if iterations >= maxIterations {
                for call in calls {
                    await onEvent(.toolStarted(
                        tool: call.name,
                        arguments: call.emulatedArguments(),
                        callID: call.id.isEmpty ? UUID().uuidString : call.id))
                }
                await onEvent(.finished(finishReason: "iteration limit"))
                return .noFinalAnswer
            }
            // Сначала одобрения (последовательно: карточки), затем исполнение:
            // независимые read-only вызовы одного ответа идут параллельно.
            var decisions: [(call: NativeToolCall, callID: String,
                             toolCall: WebToolCall, verdict: TurnApprovalVerdict)] = []
            let approvalBegin = timeline.begin(.approval)
            let batchSources = try await externalSources(of: calls)
            for (index, call) in calls.enumerated() {
                try Task.checkCancellation()
                let arguments = call.emulatedArguments()
                let callID = call.id.isEmpty ? UUID().uuidString : call.id
                let toolCall = WebToolCall(name: call.name, arguments: arguments)
                // Мутацию из той же пачки тоже подтверждает пользователь.
                // Не считаем внешний вызов собственным соседом (например, единственный MCP).
                let neighbour = batchSources.first { $0.index != index }?.source
                let gatedBy = WebToolAccessGate.isMutating(toolCall) ? (externalSource ?? neighbour) : nil
                let verdict: TurnApprovalVerdict
                if let gatedBy {
                    verdict = await approvals.approveAfterExternalRead(
                        tool: call.name, arguments: arguments, source: gatedBy)
                } else {
                    verdict = await approvals.approve(tool: call.name, arguments: arguments)
                }
                try Task.checkCancellation()
                decisions.append((call, callID, toolCall, verdict))
            }
            await onEvent(.console(timeline.finish(.approval, since: approvalBegin, step: iterations)))
            let toolsBegin = timeline.begin(.tools)
            // Approval, observers, and an executor may resume after Stop.
            // A cancelled turn must not start more work or publish late results.
            try Task.checkCancellation()
            var parallelResults: [String: String] = [:]
            try await withThrowingTaskGroup(of: (String, String).self) { group in
                for item in decisions where item.verdict == .allow {
                    try Task.checkCancellation()
                    guard !WebToolAccessGate.isMutating(item.toolCall),
                          await executor.canRunInParallel(item.toolCall) else { continue }
                    try Task.checkCancellation()
                    await onEvent(.toolStarted(
                        tool: item.call.name, arguments: item.toolCall.arguments, callID: item.callID))
                    try Task.checkCancellation()
                    group.addTask {
                        try Task.checkCancellation()
                        return (item.callID, await self.executor.execute(item.toolCall))
                    }
                }
                for try await (callID, result) in group {
                    parallelResults[callID] = result
                }
            }
            var finishedCalls: [(call: NativeToolCall, callID: String, result: String)] = []
            for item in decisions {
                try Task.checkCancellation()
                let result: String
                let mutation = item.verdict == .allow && WebToolAccessGate.isMutating(item.toolCall)
                if let parallel = parallelResults[item.callID] {
                    result = parallel
                    externalSource = await recordExternalSource(
                        item.toolCall, current: externalSource, onEvent: onEvent)
                } else {
                    switch item.verdict {
                    case .allow:
                        await onEvent(.toolStarted(
                            tool: item.call.name, arguments: item.toolCall.arguments, callID: item.callID))
                        try Task.checkCancellation()
                        result = await executor.execute(item.toolCall)
                        // Publish a write receipt before any cancellable logging or provenance lookup.
                        if mutation {
                            await onEvent(.toolFinished(tool: item.call.name, callID: item.callID, result: result))
                        }
                        try Task.checkCancellation()
                        externalSource = await recordExternalSource(
                            item.toolCall, current: externalSource, onEvent: onEvent)
                    case .deny(let reason):
                        result = reason
                    }
                }
                finishedCalls.append((item.call, item.callID, result))
                if item.verdict == .allow, item.call.name == WebEmulatedTool.writeFile.rawValue,
                   result.hasPrefix("ok: wrote "), let content = item.toolCall.arguments["content"] {
                    await onEvent(.console("write_file bytes=\(content.utf8.count)"))
                }
                try Task.checkCancellation()
                if !mutation {
                    await onEvent(.toolFinished(tool: item.call.name, callID: item.callID, result: result))
                }
            }
            try Task.checkCancellation()
            // Параллельные чтения и последовательные вызовы — один интервал:
            // этапы не пересекаются, двойного учёта нет.
            await onEvent(.console(timeline.finish(.tools, since: toolsBegin, step: iterations)))
            // История для модели: нативный протокол или текстовый блок
            // результатов (провайдеры без поддержки tools).
            switch messageStyle {
            case .native:
                conversation.append(DirectChatMessage(role: "assistant", content: text, toolCalls: calls))
                for item in finishedCalls {
                    conversation.append(DirectChatMessage(
                        role: "tool", content: item.result, toolCallID: item.callID))
                }
            case .text:
                conversation.append(DirectChatMessage(role: "assistant", content: text))
                let block = finishedCalls.map {
                    WebToolProtocolEmulator.formatToolResult(name: $0.call.name, result: $0.result)
                }.joined(separator: "\n")
                conversation.append(DirectChatMessage(role: "user", content: block))
            }
        }
        await onEvent(.finished(finishReason: "iteration limit"))
        return .noFinalAnswer
    }

    /// - Input: only the terminating no-call round, its stream terminal and pending tool progress.
    /// - Output: whether this round produced a positively identified visible final answer.
    /// - What: distinguishes a reasonless transport terminal from EOF and leaves ambiguous rounds uncredited.
    /// - Dependencies: ToolProtocolStripping, StreamContinuationLogic, WebToolProtocolEmulator.
    private static func answerCompletion(text: String, sawTransportFinish: Bool, finishReason: String?,
                                         hasUnresolvedToolProgress: Bool) -> Completion {
        guard !Task.isCancelled, sawTransportFinish, !hasUnresolvedToolProgress,
              finishReason == nil || finishReason?.lowercased() == "stop",
              !StreamContinuationLogic.hasOpenToolBlock(text),
              WebToolProtocolEmulator.malformedToolCall(from: text) == nil,
              !ToolProtocolStripping.visibleText(from: text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .noFinalAnswer }
        return .finalAnswer
    }

    /// - Input: исполненный вызов, текущий внешний источник и колбэк событий.
    /// - Output: новый внешний источник (прежний, если ничего не изменилось).
    /// - What: первый источник, прочитанный ходом, запоминается и сообщается
    ///   подписчику (книга, п. 8.2).
    /// - Dependencies: `UntrustedToolOutput`.
    private func recordExternalSource(
        _ call: WebToolCall,
        current: String?,
        onEvent: @escaping @Sendable (TurnEvent) async -> Void
    ) async -> String? {
        guard current == nil, let source = await executor.externalSource(of: call) else { return current }
        await onEvent(.externalSourceRead(source: source))
        return source
    }

    /// - Input: вызовы одного ответа в порядке выдачи модели.
    /// - Output: индексы и названия источников, внешних для данного исполнителя.
    /// - What: проверяет всю пачку до одобрений, даже когда запись стоит перед чтением.
    /// - Dependencies: `TurnToolExecuting.externalSource`, `Task.checkCancellation`.
    private func externalSources(of calls: [NativeToolCall]) async throws -> [(index: Int, source: String)] {
        guard calls.count > 1 else { return [] }
        var sources: [(index: Int, source: String)] = []
        for (index, call) in calls.enumerated() {
            try Task.checkCancellation()
            let tool = WebToolCall(name: call.name, arguments: call.emulatedArguments())
            if let source = await executor.externalSource(of: tool) {
                sources.append((index, source))
            }
        }
        return sources
    }
}

/// Настоящий исполнитель инструментов уже умеет `execute(_:)` — движку этого
/// достаточно (книга, п. 3.1).
extension ProjectWebToolExecutor: TurnToolExecuting {
    /// - Input: вызов инструмента.
    /// - Output: true для независимых чтений.
    /// - What: мутации, сеть/браузер, вопросы и субагенты не параллелятся.
    /// - Dependencies: `WebToolAccessGate.isMutating`.
    package func canRunInParallel(_ call: WebToolCall) async -> Bool {
        guard !WebToolAccessGate.isMutating(call) else { return false }
        let parallelSafe: Set<String> = [
            "read_file", "list_dir", "grep", "glob", "code_search", "read_symbol",
            "git_status", "git_diff", "git_log", "todo_read", "task_list",
            "lsp", "skill", "wait_background", "list_background",
        ]
        return parallelSafe.contains(WebToolProtocolEmulator.canonicalized(call).name)
    }
}
