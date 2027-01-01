import Foundation
import MyCoderCore

/// Единственный движок хода (книга, п. 3.1): контекст → стрим → разбор →
/// одобрения → исполнение → результат. Транспорт, исполнитель и одобрения
/// подключаются протоколами, поэтому движок работает без SwiftUI.
package actor TurnEngine {
    /// Presentation receipt only. A normal return can also mean a limit, a partial call, or no answer.
    package enum Completion: Equatable, Sendable {
        case finalAnswer, noFinalAnswer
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
                 now: @escaping @Sendable () -> Date = { TurnTimeline.monotonicNow() }) {
        self.transport = transport
        self.executor = executor
        self.approvals = approvals
        self.repairer = repairer
        self.clock = now
    }

    /// Провести один ход до финального ответа.
    ///
    /// - Input: запрос, потолок итераций, необязательный поставщик
    ///   дополнительных сообщений перед итерацией, таймлайн владельца хода и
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
                     beforeIteration: (@Sendable () async -> TurnIterationInput)? = nil,
                     userTimeline: TurnTimeline? = nil,
                     historyCapture: OrdinaryWireTurnCapture? = nil,
                     onEvent: @escaping @Sendable (TurnEvent) async -> Void) async throws -> Completion {
        // A caller-owned timeline includes context and committing the result.
        let timeline = userTimeline ?? TurnTimeline(now: clock)
        if let line = timeline.finishPreparation() { await onEvent(.console(line)) }
        let terminalBuffer = historyCapture == nil ? nil : OrdinaryWireFinishBuffer()
        let forward: @Sendable (TurnEvent) async -> Void = { event in
            if case .finished = event, userTimeline == nil, let line = timeline.summary(completed: true) {
                await onEvent(.console(line))
            }
            await onEvent(event)
        }
        let relay: @Sendable (TurnEvent) async -> Void = { event in
            if case .finished = event, let terminalBuffer {
                await terminalBuffer.hold(event)
            } else {
                await forward(event)
            }
        }
        do {
            try await historyCapture?.start(request.messages.last)
            let completion = try await runLoop(request, maxIterations: maxIterations,
                beforeIteration: beforeIteration, timeline: timeline, historyCapture: historyCapture, onEvent: relay)
            if historyCapture != nil { try Task.checkCancellation() }
            try await historyCapture?.finish(completion == .finalAnswer ? .completed : .interrupted)
            await historyCapture?.emitRepeatDiagnostic()
            if let terminalBuffer {
                // A successful durable terminal checkpoint is the winner.
                // Later Task cancellation cannot revoke that accepted state.
                if let event = await terminalBuffer.take() { await forward(event) }
            }
            return completion
        } catch {
            // Preserve ordinary errors on ambiguous/failed checkpoint writes.
            // A proved no-write terminal Stop is converted exactly once by
            // the capture; never send its interrupted CAS a second time.
            var terminalError: Error = error
            if (error as? OrdinaryWireTurnCapture.CaptureError) == .terminalAdmissionLostToStop {
                terminalError = CancellationError()
            } else {
                let interrupted = error is CancellationError || error is DirectStreamPartialReplyInterrupted || Task.isCancelled
                do {
                    try await historyCapture?.finish(interrupted ? .interrupted : .failed)
                } catch OrdinaryWireTurnCapture.CaptureError.terminalAdmissionLostToStop {
                    terminalError = CancellationError()
                } catch { /* ambiguous or unavailable checkpoint: never retry */ }
            }
            await historyCapture?.emitRepeatDiagnostic()
            timeline.markInterruption()
            if userTimeline == nil, let line = timeline.summary(completed: false) { await onEvent(.console(line)) }
            throw terminalError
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
                         beforeIteration: (@Sendable () async -> TurnIterationInput)?,
                         timeline: TurnTimeline,
                         historyCapture: OrdinaryWireTurnCapture?,
                         onEvent: @escaping @Sendable (TurnEvent) async -> Void) async throws -> Completion {
        var conversation = request.messages
        var tools = request.tools
        var messageStyle = request.toolMessageStyle
        var iterations = 0
        var critic = TurnProgressCritic()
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
        var nextOrdinaryIteration: OrdinaryPhysicalIteration = .normal
        var outputDisplay = OrdinaryOutputDisplayLogic.State()
        var hasLiveCards = false
        while iterations < maxIterations {
            iterations += 1
            try Task.checkCancellation()
            // Асинхронный возврат в чат: фоновая задача, завершившаяся между
            // итерациями, приходит модели сообщением (owner 2026-12-08).
            if iterations > 1, let beforeIteration {
                let begin = timeline.begin(.background)
                let input = await beforeIteration()
                try Task.checkCancellation()
                try await OrdinaryWireTurnCapture.appendBackground(input, capture: historyCapture, to: &conversation)
                if externalSource == nil, !input.messages.isEmpty, let source = input.firstExternalSource {
                    externalSource = source
                    await onEvent(.externalSourceRead(source: source))
                    try Task.checkCancellation()
                }
                await onEvent(.console(timeline.finish(.background, since: begin, step: iterations)))
            }
            // Флаг «прошлый ответ был битым» живёт ровно один раунд.
            let hadMalformedFeedbackLastRound = previousWasMalformedFeedback
            previousWasMalformedFeedback = false
            try Task.checkCancellation()
            let modelBegin = timeline.begin(.model)
            let ordinaryIteration = nextOrdinaryIteration
            nextOrdinaryIteration = .normal
            let isOutputTail = ordinaryIteration == .confirmedOutputContinuation
            if !isOutputTail { outputDisplay.reset() }
            let stream = try await transport.stream(TurnRequest(
                messages: conversation,
                model: request.model,
                parameters: request.parameters,
                tools: tools, toolMessageStyle: messageStyle, ordinaryIteration: ordinaryIteration))
            if iterations == 1, let repairer {
                try Task.checkCancellation()
                await repairer.turnStarted()
                try Task.checkCancellation()
            }
            var text = ""
            var calls: [NativeToolCall] = []
            var sawTransportFinish = false
            var finishReason: String?
            var repairSource: ToolCallRepairSource?
            if hasLiveCards {
                await onEvent(.toolProgress([]))
                hasLiveCards = false
            }
            do {
                for try await event in stream {
                    switch event {
                    case .requestStarted:
                        await onEvent(.requestStarted)
                    case .retryWaiting(let attempt, let until):
                        await onEvent(.retryWaiting(attempt: attempt, until: until))
                    case .text(let current):
                        // Транспорт отдаёт накопленный текст итерации.
                        text = current
                        // Never put the aggregate display into the actual history.
                        await onEvent(.text(outputDisplay.project(current, continuing: isOutputTail).display))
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
                    case .repairResponseOrigin(let source):
                        repairSource = source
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
            } catch {
                // Preserve the actually received partial prose once, but never
                // manufacture a native batch from an unverified stream tail.
                if !text.isEmpty { try? await historyCapture?.assistant(text) } // best-effort: retain partial; preserve original transport error.
                throw error
            }
            await onEvent(.console(timeline.finish(.model, since: modelBegin, step: iterations)))
            // A clean exact replay (including a long full fragment) is actual
            // history, not additional visible progress or a confirmed final answer.
            if isOutputTail, sawTransportFinish, calls.isEmpty, outputDisplay.project(text, continuing: true).noProgress {
                if !text.isEmpty { try await historyCapture?.assistant(text) }
                await onEvent(.notice("The provider repeated the previous output without continuing. Partial answer retained."))
                await onEvent(.finished(finishReason: finishReason))
                return .noFinalAnswer
            }
            let hasUnresolvedToolProgress = hasLiveCards
            try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
            let verifiedRepairSource = sawTransportFinish ? repairSource : nil
            if let verifiedRepairSource, let repairer {
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
                await repairer.observedResponse(from: verifiedRepairSource)
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
            }
            if hasLiveCards && !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                await onEvent(.toolProgress([]))
                hasLiveCards = false
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
            }
            // У старого прокси [DONE] приходит даже посреди объекта. Отклоняем
            // всю группу до одобрения, чтобы переиздание не повторило часть действий.
            if !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason),
               calls.contains(where: IncompleteToolCallLogic.hasInvalidArguments)
                || (finishReason == nil && IncompleteToolCallLogic.hasUnclosedObject(in: text)) {
                await onEvent(.console("Incomplete tool JSON. No calls executed."))
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
                guard iterations < maxIterations, malformedFeedbackCount < 2 else {
                    if !text.isEmpty { try await historyCapture?.assistant(text) }
                    await onEvent(.finished(finishReason: "incomplete tool JSON"))
                    return .noFinalAnswer
                }
                malformedFeedbackCount += 1
                previousWasMalformedFeedback = true
                try await OrdinaryWireTurnCapture.appendCorrection(
                    assistant: text.isEmpty ? nil : text,
                    feedback: "Your tool call JSON was incomplete. Nothing was executed. Re-emit the COMPLETE call with valid arguments.",
                    capture: historyCapture, to: &conversation)
                continue
            }
            // Ремонт только для текстового протокола (п. 2.1): в нативном ходе
            // вызовы приходят структурой, и проза ответа протоколом не
            // считается. Ответ, оборванный лимитом, не ремонтируется (п. 2.4).
            var repairTimedOut = false
            if calls.isEmpty, tools == nil, let repairer,
               !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
                let begin = timeline.begin(.repair)
                let repair = await repairer.repair(response: text, finishReason: finishReason,
                                                   conversation: conversation, source: verifiedRepairSource)
                // Stop can arrive while either repair request is suspended.
                // Preserve the received prose before refusing a late result.
                try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
                repairTimedOut = repair.timedOut && repair.calls.isEmpty
                calls = repair.calls.map { call in
                    NativeToolCall(id: UUID().uuidString, name: call.name,
                                   arguments: NativeToolCall.jsonArguments(call.arguments),
                                   argumentSource: .emulated)
                }
                await onEvent(.console(timeline.finish(.repair, since: begin, step: iterations)))
            }
            try await OrdinaryWireTurnCapture.checkStop(retaining: text, capture: historyCapture)
            if calls.isEmpty {
                // Обрыв лимитом без вызова: просим продолжить, ход не кончается
                // (п. 1.1/1.3). Потолок итераций прекращает возможный цикл.
                if StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) {
                    truncationCount = OutputLimitWarningLogic.nextCount(
                        finishReason: finishReason, previous: truncationCount)
                    if OutputLimitWarningLogic.shouldShowCard(count: truncationCount) {
                        // Дальше не продолжаем молча: карточка «поднять лимит?».
                        truncationCount = 0
                        if !text.isEmpty { try await historyCapture?.assistant(text) }
                        await onEvent(.outputLimitWarning)
                        await onEvent(.finished(finishReason: finishReason))
                        return .noFinalAnswer
                    }
                    // Обрыв посреди блока вызова: подсказка писать файл частями
                    // через write_file + append_file, а не «продолжай» вслепую.
                    let hint = StreamContinuationLogic.looksLikeToolCallAttempt(text)
                        ? TruncatedResponseLogic.modelFeedback(
                            completionTokens: nil, contentChars: text.count)
                        : StreamContinuationLogic.continuationPrompt
                    let isOrdinary = historyCapture != nil
                    try await OrdinaryWireTurnCapture.appendCorrection(
                        assistant: text, feedback: hint, kind: isOrdinary ? .outputContinuation : .validationFeedback,
                        capture: historyCapture, to: &conversation)
                    if isOrdinary {
                        outputDisplay.remember(text, continuing: isOutputTail)
                        nextOrdinaryIteration = .confirmedOutputContinuation
                    }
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
                        try await OrdinaryWireTurnCapture.appendCorrection(
                            assistant: text, feedback: feedback, capture: historyCapture, to: &conversation)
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
                    try await OrdinaryWireTurnCapture.appendCorrection(
                        assistant: text, feedback: DanglingIntentLogic.nudgeMessage,
                        capture: historyCapture, to: &conversation)
                    continue
                }
                truncationCount = 0
                if !text.isEmpty { try await historyCapture?.assistant(text) }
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
                    if !text.isEmpty { try await historyCapture?.assistant(text) }
                    await onEvent(.outputLimitWarning)
                    await onEvent(.finished(finishReason: finishReason))
                    return .noFinalAnswer
                }
                // Обрезанный вызов не исполняется (п. 1.1): модели уходит
                // просьба писать файл частями через write_file + append_file.
                // Ordinary physical transport never publishes pending native or
                // emulated calls after a length finish; keep this defensive
                // branch provenance-correct for any future admitted transport.
                let isOrdinary = historyCapture != nil
                try await OrdinaryWireTurnCapture.appendCorrection(
                    assistant: text, feedback: TruncatedResponseLogic.modelFeedback(
                        completionTokens: nil, contentChars: text.count),
                    kind: isOrdinary ? .outputContinuation : .validationFeedback,
                    capture: historyCapture, to: &conversation)
                if isOrdinary {
                    outputDisplay.remember(text, continuing: isOutputTail)
                    nextOrdinaryIteration = .confirmedOutputContinuation
                }
                continue
            }
            if let historyCapture {
                calls = try await historyCapture.beginBatch(calls, assistant: text, style: messageStyle)
            }
            try Task.checkCancellation()
            // Лимит шагов: вызовы уже не исполняются, их результат не вернётся
            // модели. Показываем их как начатые (UI пометит лимитом).
            if iterations >= maxIterations {
                for call in calls {
                    await onEvent(.toolStarted(
                        tool: call.name,
                        arguments: TransportToolCalls.executionCall(call).arguments,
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
                let callID = call.id.isEmpty ? UUID().uuidString : call.id
                let toolCall = TransportToolCalls.executionCall(call)
                // Мутацию из той же пачки тоже подтверждает пользователь.
                // Не считаем внешний вызов собственным соседом (например, единственный MCP).
                let neighbour = batchSources.first { $0.index != index }?.source
                let gatedBy = WebToolAccessGate.isMutating(toolCall) ? (externalSource ?? neighbour) : nil
                let verdict: TurnApprovalVerdict
                if let correction = critic.correction(for: toolCall, iteration: iterations) {
                    verdict = .deny(reason: correction)
                    await onEvent(.notice(correction))
                } else if let gatedBy {
                    verdict = await approvals.approveAfterExternalRead(toolCall, source: gatedBy,
                        pendingExternalReadInBatch: neighbour != nil)
                } else {
                    verdict = await approvals.approve(toolCall)
                }
                if case .deny(let reason) = verdict {
                    try await historyCapture?.result(callID: callID, kind: .denied, text: reason)
                }
                try Task.checkCancellation()
                decisions.append((call, callID, toolCall, verdict))
            }
            await onEvent(.console(timeline.finish(.approval, since: approvalBegin, step: iterations)))
            let toolsBegin = timeline.begin(.tools)
            // Approval, observers, and an executor may resume after Stop.
            // A cancelled turn must not start more work or publish late results.
            try Task.checkCancellation()
            var parallelResults: [Data: TurnToolExecution] = [:]
            try await withThrowingTaskGroup(of: (String, TurnToolExecution).self) { group in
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
                        return (item.callID, await self.executor.executeOutcome(item.toolCall))
                    }
                }
                for try await (callID, result) in group {
                    parallelResults[Data(callID.utf8)] = result
                    try await historyCapture?.result(callID: callID, outcome: result)
                }
            }
            if parallelResults.values.contains(where: { $0.disposition == .cancelled }) { throw CancellationError() }
            var finishedCalls: [(call: NativeToolCall, callID: String, result: String)] = []
            var noFreshBatch = !decisions.isEmpty
            var repeatBlockObserved = false
            for item in decisions {
                try Task.checkCancellation()
                let outcome: TurnToolExecution
                let mutation = item.verdict == .allow && WebToolAccessGate.isMutating(item.toolCall)
                if let parallel = parallelResults[Data(item.callID.utf8)] {
                    outcome = parallel
                    if outcome.mayHaveResultProvenance {
                        externalSource = try await recordExternalSource(
                            item.toolCall, current: externalSource, onEvent: onEvent)
                    }
                } else {
                    switch item.verdict {
                    case .allow:
                        await onEvent(.toolStarted(
                            tool: item.call.name, arguments: item.toolCall.arguments, callID: item.callID))
                        try Task.checkCancellation()
                        outcome = await executor.executeOutcome(item.toolCall)
                        // Publish a write receipt before any cancellable logging or provenance lookup.
                        if mutation, outcome.disposition != .cancelled {
                            await onEvent(.toolFinished(tool: item.call.name, callID: item.callID, result: outcome.text))
                        }
                        try await historyCapture?.result(callID: item.callID, outcome: outcome)
                        if outcome.disposition == .cancelled { throw CancellationError() }
                        try Task.checkCancellation()
                        if outcome.mayHaveResultProvenance {
                            externalSource = try await recordExternalSource(
                                item.toolCall, current: externalSource, onEvent: onEvent)
                        }
                    case .deny(let reason):
                        outcome = TurnToolExecution(text: reason, disposition: .denied)
                    }
                }
                critic.observe(item.toolCall, outcome: outcome)
                let result = outcome.text
                repeatBlockObserved = repeatBlockObserved || outcome.repeatBlocked
                noFreshBatch = noFreshBatch && (outcome.repeatBlocked || outcome.cachedReplay) && !mutation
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
            try Task.checkCancellation()
            if critic.exhausted {
                await onEvent(.finished(finishReason: "tool repetition without progress"))
                return .noFinalAnswer
            }
            if repeatBlockObserved && noFreshBatch {
                await onEvent(.notice("Stopped repeated local directory listing after two identical missing-path failures. No third identical listing was run."))
                try Task.checkCancellation()
                await onEvent(.finished(finishReason: "tool repetition without progress"))
                return .noFinalAnswer
            }
            // История для модели: нативный протокол или текстовый блок
            // результатов (провайдеры без поддержки tools).
            switch messageStyle {
            case .native:
                conversation.append(DirectChatMessage(role: "assistant", content: text, toolCalls: calls))
                for item in finishedCalls {
                    conversation.append(DirectChatMessage(
                        role: "tool", content: item.result, toolCallID: item.callID))
                }
                try await historyCapture?.batchAppended(feedback: nil)
            case .text:
                conversation.append(DirectChatMessage(role: "assistant", content: text))
                let block = finishedCalls.map {
                    WebToolProtocolEmulator.formatToolResult(name: $0.call.name, result: $0.result)
                }.joined(separator: "\n")
                conversation.append(DirectChatMessage(role: "user", content: block))
                try await historyCapture?.batchAppended(feedback: block)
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
    ) async throws -> String? {
        try Task.checkCancellation()
        guard current == nil else { return current }
        let source = await executor.externalSource(of: call)
        try Task.checkCancellation()
        guard let source else { return current }
        await onEvent(.externalSourceRead(source: source))
        try Task.checkCancellation()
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
            let tool = TransportToolCalls.executionCall(call)
            if let source = await executor.externalSource(of: tool) {
                sources.append((index, source))
            }
            try Task.checkCancellation()
        }
        return sources
    }
}
