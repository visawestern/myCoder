import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging

/// Транспорт прямого хода с ротацией моделей (книга, п. 2.2/3.1): держит
/// цепочку моделей, повторы и переход на следующую при лимите, не завися
/// от SwiftUI. Один сетевой раунд стримит `DirectChatStreamer`, при отказе
/// SSE-эндпоинта (400/405/422/501) падает на одноразовый completion.
package final class RotatingChatTransport: ChatTransport {
    private let targets: [RotationTarget]
    private let currentTargets: (@MainActor () -> [RotationTarget])?
    private let authorizeTarget: (@MainActor @Sendable (RotationTarget) throws -> Void)?
    private let onProviderHealth: (@MainActor @Sendable (String, ProviderHealthState) -> Void)?
    private let session: URLSession?
    private let retryNow: RetryNowSignal?
    /// Часы тишины стрима (книга, п. 1.3): порог карточки и её действия.
    private let consoleSessionID: String?
    private let console: ChatConsole?
    private let silenceMinutes: Int
    private let reconnectSignal: StreamReconnectSignal?
    private let onSilence: (@MainActor (String?) -> Void)?
    private let onSilenceCard: (@MainActor (String) -> Void)?
    /// Совет оркестратора «повторить эту модель / перейти на следующую».
    private let advisor: ((RotationTarget, String) async -> RotationAdvice?)?
    /// Структурное переключение модели (журнал маршрутов в UI).
    private let onSwitch: ((RotationTarget, RotationTarget, RotationSwitchReason) -> Void)?
    /// Транспорт одноразового completion для SSE-отката (в тестах подменяется).
    private let fallbackTransport: DirectChatTransport
    /// Гейт квот приложения (nil — без учёта квот).
    private let quotaGate: QuotaGate?
    /// Паузы моделей приложения: переживают ход.
    private let cooldowns: ModelCooldownStore
    /// Исправления слишком большого запроса внутри хода (max_tokens).
    /// Экземпляр принадлежит одному ходу: движок вызывает `stream`
    /// последовательно, поэтому гонки нет (strict concurrency модуля выключен).
    private let fixes = RequestParameterFixes()
    /// Модель, ответившая на прошлый запрос хода (п. 1.8): следующий запрос
    /// считает смену от неё, так что возврат на приоритетную виден в чате.
    private let lastTarget = Mutex<RotationTarget?>(nil)
    /// Display evidence for the same successful round; never consulted by the runner.
    private let lastVerifiedAnswer = Mutex<ModelAssignment?>(nil)

    package init(targets: [RotationTarget],
                 currentTargets: (@MainActor () -> [RotationTarget])? = nil,
                 authorizeTarget: (@MainActor @Sendable (RotationTarget) throws -> Void)? = nil,
                 onProviderHealth: (@MainActor @Sendable (String, ProviderHealthState) -> Void)? = nil,
                 session: URLSession? = nil,
                 retryNow: RetryNowSignal? = nil,
                 consoleSessionID: String? = nil,
                 console: ChatConsole? = nil,
                 silenceMinutes: Int = 10,
                 reconnectSignal: StreamReconnectSignal? = nil,
                 onSilence: (@MainActor (String?) -> Void)? = nil,
                 onSilenceCard: (@MainActor (String) -> Void)? = nil,
                 advisor: ((RotationTarget, String) async -> RotationAdvice?)? = nil,
                 onSwitch: ((RotationTarget, RotationTarget, RotationSwitchReason) -> Void)? = nil,
                 fallbackTransport: DirectChatTransport = URLSessionDirectChatTransport(),
                 quotaGate: QuotaGate? = nil,
                 cooldowns: ModelCooldownStore = ModelCooldownStore()) {
        self.targets = targets
        self.currentTargets = currentTargets
        self.authorizeTarget = authorizeTarget
        self.onProviderHealth = onProviderHealth
        self.session = session
        self.retryNow = retryNow
        self.consoleSessionID = consoleSessionID
        self.console = console
        self.silenceMinutes = silenceMinutes
        self.reconnectSignal = reconnectSignal
        self.onSilence = onSilence
        self.onSilenceCard = onSilenceCard
        self.advisor = advisor
        self.onSwitch = onSwitch
        self.fallbackTransport = fallbackTransport
        self.quotaGate = quotaGate
        self.cooldowns = cooldowns
    }

    /// - Input: none.
    /// - Output: identifiers only when the most recent successful round has verified wire evidence.
    /// - What: lets the chat record the winner only after its own completion is accepted.
    /// - Dependencies: lastVerifiedAnswer.
    package func lastSuccessfulAssignment() -> ModelAssignment? {
        lastVerifiedAnswer.withLock { $0 }
    }

    /// - Input: запрос шага.
    /// - Output: поток событий транспорта.
    /// - What: без списка ротации повторяет ту же модель по политике
    ///   бесконечных повторов; со списком ведёт `ModelRotationRunner` и
    ///   сообщает о переключениях/ожидании служебными строками.
    /// - Dependencies: `RequestRetryPolicy`, `ModelRotationRunner`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await self.run(request: request, continuation: continuation)
                    continuation.yield(.finish(reason: result.finishReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// - Input: запрос и поток событий.
    /// - Output: финальный результат последней попытки.
    /// - What: выбор режима повторов и прогон ротации.
    /// - Dependencies: `RequestRetryPolicy`, `ModelRotationRunner`.
    private func run(request: TurnRequest,
                     continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) async throws -> DirectChatResult {
        // Keep the captured primary. The backup list can change even during a solo retry.
        var runner = ModelRotationRunner(targets: targets, store: cooldowns)
        runner.currentTargets = currentTargets
        runner.onSingleRetry = { notice in
            if !notice.isCountdown {
                continuation.yield(.retryWaiting(attempt: notice.nextAttempt,
                                                 until: notice.now.addingTimeInterval(notice.delaySeconds)))
            }
            continuation.yield(.notice("⚠︎ " + notice.text))
        }
        runner.retryNow = retryNow
        runner.reduceRequest = { [fixes] target in fixes.reduce(model: target.model) }
        runner.advisor = advisor
        runner.previous = lastTarget.withLock { $0 }
        let report: (RotationEvent) -> Void = { event in
            switch event {
            case .waiting(let until):
                continuation.yield(.retryWaiting(attempt: nil, until: until))
            case .retrying(_, let attempt, let delay, _):
                continuation.yield(.retryWaiting(attempt: attempt, until: Date().addingTimeInterval(delay)))
            default:
                break
            }
            continuation.yield(.notice(Self.note(for: event)))
            if case .switched(let from, let to, let reason) = event {
                self.onSwitch?(from, to, reason)
            }
        }
        let outcome = try await runner.run(onEvent: report, onCountdown: { event in
            continuation.yield(.notice(Self.note(for: event)))
        }, operation: { target in
            try await self.attempt(target: target, request: request, continuation: continuation)
        })
        lastTarget.withLock { $0 = outcome.target }
        lastVerifiedAnswer.withLock {
            $0 = outcome.value.wireEvidence == .cleanTerminal
                ? ModelAssignment(providerID: outcome.target.providerID, modelID: outcome.target.model) : nil
        }
        return outcome.value
    }

    /// - Input: цель, запрос и поток событий.
    /// - Output: результат одного раунда.
    /// - What: стримит текст/reasoning/usage/вызовы; при отказе SSE-эндпоинта
    ///   повторяет запрос одноразовым completion.
    /// - Dependencies: `DirectChatStreamer`, `DirectChatClient`,
    ///   `StreamContinuationLogic`, `WebToolProtocolEmulator`.
    private func attempt(target: RotationTarget,
                         request: TurnRequest,
                         continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) async throws -> DirectChatResult {
        // Only this scope knows which provider actually handled the request,
        // including fallback, a failed primary and the successful backup.
        do {
            let result = try await send(target: target, request: request, continuation: continuation)
            if !Task.isCancelled { await onProviderHealth?(target.providerID, .ok) }
            return result
        } catch {
            if !Task.isCancelled, !(error is CancellationError), !(error is DirectRouteInvalidated) {
                await onProviderHealth?(target.providerID, ProviderHealthLogic.classify(error: error))
            }
            throw error
        }
    }

    /// - Input: authorized target candidate, request and stream continuation.
    /// - Output: answer after any protocol fallback, or the transport error.
    /// - What: revalidates the route at each physical dispatch.
    /// - Dependencies: DirectRequestDispatch, DirectChatStreamer, DirectChatClient.
    private func send(target: RotationTarget,
                      request: TurnRequest,
                      continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) async throws -> DirectChatResult {
        let authorizeDispatch: DirectRequestDispatch.Authorization?
        if let authorizeTarget {
            authorizeDispatch = { try authorizeTarget(target) }
        } else {
            authorizeDispatch = nil
        }
        // Each real dispatch emits its own start after the last safety check.
        // A blocked correction, reconnect or completion fallback emits none.
        let onDispatchStarted: @Sendable () -> Void = { _ = continuation.yield(.requestStarted) }
        let parameters = fixes.parameters(for: target.model)
        let rejectedTools = Mutex(false)
        do {
            var lastReasoning = 0
            var progress = StreamingToolProgress()
            let result = try await DirectChatStreamer.stream(
                baseURL: target.baseURL,
                apiKey: target.apiKey,
                providerID: target.providerID,
                model: target.model,
                messages: request.messages,
                parameters: parameters,
                silenceMinutes: silenceMinutes,
                tools: request.tools,
                reconnectSignal: reconnectSignal,
                retryNow: retryNow,
                quotaGate: quotaGate,
                onQuotaWait: { message in continuation.yield(.notice(message)) },
                session: session,
                onNotice: { notice in continuation.yield(.notice(notice)) },
                onToolsRejected: { rejectedTools.withLock { $0 = true } },
                onSilence: onSilence,
                onSilenceCard: onSilenceCard,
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
            // Меняем протокол только для ответа выигравшей попытки ротации.
            if rejectedTools.withLock({ $0 }) { continuation.yield(.textToolFallback) }
            // Нативные вызовы или текстовые блоки, но не оба сразу (п. 2.1).
            for call in TransportToolCalls.resolve(
                native: result.toolCalls, content: result.content, finishReason: result.finishReason) {
                continuation.yield(.toolCall(call))
            }
            if let usage = result.usage { continuation.yield(.usage(usage)) }
            continuation.yield(.rawEvents(result.rawEvents))
            return result
        } catch let error as DirectChatError {
            guard case .http(let status, _) = error,
                  [400, 405, 422, 501].contains(status),
                  status == 501 || ModelRotationLogic.classify(error) == .broken else { throw error }
            // Провайдер не умеет SSE: один обычный completion тем же телом.
            continuation.yield(.console("SSE failed HTTP \(status) → completion fallback"))
            let completion: (Bool) async throws -> DirectChatResult = { [self] textOnly in
                try await DirectChatClient.send(
                    baseURL: target.baseURL,
                    apiKey: target.apiKey,
                    providerID: target.providerID,
                    model: target.model,
                    messages: textOnly ? TransportToolCalls.textHistory(request.messages) : request.messages,
                    parameters: parameters,
                    tools: textOnly ? nil : request.tools,
                    transport: fallbackTransport,
                    quotaGate: quotaGate,
                    onQuotaWait: { message in continuation.yield(.notice(message)) },
                    authorizeDispatch: authorizeDispatch,
                    onDispatchStarted: onDispatchStarted)
            }
            var textOnly = rejectedTools.withLock { $0 }
            let fallback: DirectChatResult
            do {
                fallback = try await completion(textOnly)
            } catch let refusal as DirectChatError {
                guard !textOnly, request.tools != nil, case .http(400, _) = refusal,
                      ModelRotationLogic.classify(refusal) == .broken else { throw refusal }
                textOnly = true
                continuation.yield(.notice(L.t("Provider rejected native tools (HTTP 400): falling back to text tool emulation")))
                fallback = try await completion(true)
            }
            if textOnly { continuation.yield(.textToolFallback) }
            continuation.yield(.text(fallback.content))
            // Откат обязан отдать и вызовы, иначе блок ```tool остаётся прозой
            // и не исполняется (ревью 860c9f4).
            for call in TransportToolCalls.resolve(
                native: fallback.toolCalls, content: fallback.content, finishReason: fallback.finishReason) {
                continuation.yield(.toolCall(call))
            }
            if let usage = fallback.usage { continuation.yield(.usage(usage)) }
            continuation.yield(.rawEvents(fallback.rawEvents))
            return fallback
        }
    }

    /// - Input: событие ротации и «сейчас».
    /// - Output: строка для чата на языке интерфейса.
    /// - What: «модель X упёрлась в лимит, продолжаю на Y», ожидание проверки,
    ///   заявленный провайдером сброс (не используется), уменьшенный запрос,
    ///   повтор той же модели, проверка модели после паузы и возврат на неё.
    /// - Dependencies: `L.t`, `ModelRotationLogic.humanDuration`.
    package static func note(for event: RotationEvent, now: Date = Date()) -> String {
        switch event {
        case .switched(let from, let to, let reason):
            let key: String
            switch reason {
            case .limit: key = "Model %@ hit its limit, continuing on %@"
            case .failing: key = "Model %@ keeps failing, continuing on %@"
            case .broken: key = "Model %@ refused the request, continuing on %@"
            case .priority: return L.t("Switched from %@ to %@ by model priority", from.model, to.model)
            case .recovered: return L.t("Model %@ works again, switched back from %@", to.model, from.model)
            }
            return L.t(key, from.model, to.model)
        case .checking(let target):
            return L.t("Model %@: limit pause is over, checking it with this request", target.model)
        case .waiting(let until):
            let formatter = DateFormatter()
            formatter.timeStyle = .medium
            let remaining = ModelRotationLogic.humanDuration(until.timeIntervalSince(now))
            return L.t("All models are unavailable, next check at %@", formatter.string(from: until)) + " (\(remaining))"
        case .claimedReset(let target, let at):
            return L.t("Model %@: provider says the limit resets in %@ (not used, checking every 5 min)",
                       target.model, ModelRotationLogic.humanDuration(at.timeIntervalSince(now)))
        case .requestReduced(let target):
            return L.t("Model %@ rejected the request size, resending with a smaller max_tokens", target.model)
        case .retrying(let target, let attempt, let delay, let error):
            return L.t("Model %@: %@ — attempt %@ in %@ s", target.model, error,
                       String(attempt), String(Int(delay.rounded())))
        }
    }
}
