import Foundation
import Synchronization
import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging

/// Один запрос OpenAI-совместимого API. Выбор цели, повторы со сменой модели
/// и состояние хода остаются у вызывающего транспорта и TurnEngine.
struct DirectTransportAttempt {
    typealias Sink = AsyncThrowingStream<TransportEvent, Error>.Continuation

    let baseURL: String
    let apiKey: String?
    let providerID: String?
    let model: String
    let parameters: ModelCallParameters
    let session: URLSession?
    let quotaGate: QuotaGate?
    let fallbackTransport: DirectChatTransport
    let silenceClock: StreamSilenceClock
    var silenceMinutes = 10
    var reconnectSignal: StreamReconnectSignal?
    var retryNow: RetryNowSignal?
    var consoleSessionID: String?
    var console: ChatConsole?
    var onSilence: (@MainActor (String?) -> Void)?
    var onSilenceCard: (@MainActor (String) -> Void)?
    var authorizeDispatch: DirectRequestDispatch.Authorization?
    var reportDispatch: (@Sendable (ContinuousClock.Instant) -> Void)?
    var usageRecorder: DirectAttemptUsageRecorder?

    /// - Input: операция транспорта, передающая промежуточные события.
    /// - Output: один отменяемый поток с единственным финалом.
    /// - What: завершает ответ после всех повторов или передаёт ошибку потребителю.
    /// - Dependencies: TransportEvent, DirectChatResult.
    static func events(_ operation: @escaping (Sink) async throws -> DirectChatResult)
        -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await operation(continuation)
                    try Task.checkCancellation()
                    continuation.yield(.finish(reason: result.finishReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// - Input: итог SSE или обычного completion и статус поддержки tools.
    /// - Output: нормализованные события вызовов, статистика и исходные ответы.
    /// - What: передаёт только вызовы выигравшей попытки, без текстовых дублей и обрезанных аргументов.
    /// - Dependencies: TransportToolCalls, TransportEvent.
    private func publish(_ result: DirectChatResult, textOnly: Bool, to continuation: Sink) {
        if textOnly { continuation.yield(.textToolFallback) }
        for call in TransportToolCalls.resolve(
            native: result.toolCalls, content: result.content, finishReason: result.finishReason) {
            continuation.yield(.toolCall(call))
        }
        if let usage = result.usage { continuation.yield(.usage(usage)) }
        continuation.yield(.rawEvents(result.rawEvents))
    }

    /// - Input: история шага, схемы и приёмник событий.
    /// - Output: ответ после успешного SSE или обычного completion.
    /// - What: проверяет допуск перед всеми POST и передаёт прогресс, отказы tools и тишину.
    /// - Dependencies: DirectRequestDispatch, DirectChatStreamer, DirectChatClient.
    func send(_ request: TurnRequest, to continuation: Sink) async throws -> DirectChatResult {
        // Each real dispatch emits its own start after the last safety check.
        // A blocked correction, reconnect or completion fallback emits none.
        let onDispatchStarted: @Sendable () -> Void = { [reportDispatch] in
            reportDispatch?(.now)
            continuation.yield(.requestStarted)
        }
        let rejectedTools = Mutex(false)
        do {
            var lastReasoning = 0
            var progress = StreamingToolProgress()
            let result = try await DirectChatStreamer.stream(
                baseURL: baseURL,
                apiKey: apiKey,
                providerID: providerID,
                model: model,
                messages: request.messages,
                parameters: parameters,
                silenceMinutes: silenceMinutes,
                silenceClock: silenceClock,
                tools: request.tools,
                requireValidToolStream: true,
                reconnectSignal: reconnectSignal,
                retryNow: retryNow,
                quotaGate: quotaGate,
                onQuotaWait: { message in continuation.yield(.notice(message)) },
                session: session,
                onNotice: { notice in continuation.yield(.notice(notice)) },
                onToolsRejected: { rejectedTools.withLock { $0 = true } },
                onSilence: { status in
                    if let onSilence { onSilence(status) }
                    else if let status { continuation.yield(.console(status)) }
                },
                onSilenceCard: { message in
                    if let onSilenceCard { onSilenceCard(message) }
                    else { continuation.yield(.notice(message)) }
                },
                onConsole: { [consoleSessionID, console] line in
                    // При «Стоп» поток событий уже может быть закрыт.
                    if let consoleSessionID {
                        Task {
                            await console?.record(consoleSessionID, line)
                        }
                    } else {
                        continuation.yield(.console(line))
                    }
                },
                onOutputLimitWarning: { continuation.yield(.outputLimitWarning) },
                authorizeDispatch: authorizeDispatch,
                usageRecorder: usageRecorder,
                onDispatchStarted: onDispatchStarted,
                onUpdate: { update in
                    continuation.yield(.text(update.content))
                    progress.publish(update, to: continuation)
                    if update.reasoning.count > lastReasoning {
                        continuation.yield(.reasoning(
                            String(update.reasoning.dropFirst(lastReasoning))))
                        lastReasoning = update.reasoning.count
                    }
                    if let usage = update.usage { continuation.yield(.usage(usage)) }
                })
            try Task.checkCancellation()
            publish(result, textOnly: rejectedTools.withLock { $0 }, to: continuation)
            return result
        } catch let error as DirectChatError {
            try Task.checkCancellation()
            guard case .http(let status, _) = error,
                  [400, 405, 422, 501].contains(status),
                  status == 501 || ModelRotationLogic.classify(error) == .broken else { throw error }
            // Провайдер не умеет SSE: один обычный completion тем же телом.
            continuation.yield(.console("SSE failed HTTP \(status) → completion fallback"))
            let completion: (Bool, OrdinaryAttemptDiagnostics.DispatchReason) async throws -> DirectChatResult = {
                [self] textOnly, dispatchReason in
                try await DirectChatClient.send(
                    baseURL: baseURL,
                    apiKey: apiKey,
                    providerID: providerID,
                    model: model,
                    messages: textOnly ? TransportToolCalls.textHistory(request.messages) : request.messages,
                    parameters: parameters,
                    tools: textOnly ? nil : request.tools,
                    transport: fallbackTransport,
                    quotaGate: quotaGate,
                    onQuotaWait: { message in continuation.yield(.notice(message)) },
                    authorizeDispatch: authorizeDispatch,
                    usageRecorder: usageRecorder,
                    diagnosticDispatchReason: dispatchReason, onDispatchStarted: onDispatchStarted)
            }
            var textOnly = rejectedTools.withLock { $0 }
            let fallback: DirectChatResult
            do {
                fallback = try await completion(textOnly, .completionFallback)
            } catch let refusal as DirectChatError {
                guard !textOnly, request.tools != nil, case .http(400, _) = refusal,
                      ModelRotationLogic.classify(refusal) == .broken else { throw refusal }
                textOnly = true
                continuation.yield(.notice(L.t("Provider rejected native tools (HTTP 400): falling back to text tool emulation")))
                fallback = try await completion(true, .nativeToolsFallback)
            }
            try Task.checkCancellation()
            continuation.yield(.text(fallback.content))
            publish(fallback, textOnly: textOnly, to: continuation)
            return fallback
        }
    }
}
