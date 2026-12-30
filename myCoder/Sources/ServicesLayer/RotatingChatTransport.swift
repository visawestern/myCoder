import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging

/// The explicit owner of this request's model parameters and quota catalog.
package struct DirectRotatingRequestSettings {
    let defaults: UserDefaults
    let providers: [CustomProvider]

    package init(defaults: UserDefaults, providers: [CustomProvider]) {
        self.defaults = defaults
        self.providers = providers
    }
}

/// Транспорт прямого хода с ротацией моделей (книга, п. 2.2/3.1): держит
/// цепочку моделей, повторы и переход на следующую при лимите, не завися
/// от SwiftUI. Один сетевой раунд стримит `DirectChatStreamer`, при отказе
/// SSE-эндпоинта (400/405/422/501) падает на одноразовый completion.
package final class RotatingChatTransport: ChatTransport {
    private let targets: [RotationTarget]
    private let currentTargets: (@MainActor () -> [RotationTarget])?
    private let authorizeTarget: (@MainActor @Sendable (RotationTarget) throws -> Void)?
    private let onProviderHealth: (@MainActor @Sendable (ProviderHealthReport) -> Void)?
    private let usageRecorder: DirectAttemptUsageRecorder?
    private let ordinaryCompaction: OrdinaryDirectCompactionSession?
    private let session: URLSession?
    private let retryNow: RetryNowSignal?
    /// Часы тишины стрима (книга, п. 1.3): порог карточки и её действия.
    private let consoleSessionID: String?
    private let console: ChatConsole?
    private let silenceMinutes: Int
    private let silenceClock: StreamSilenceClock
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
    /// The active rotation and its health/notice projections share one clock.
    /// Live defaults preserve the existing wait and do not schedule idle requests.
    private let rotationNow: @Sendable () -> Date
    private let rotationSleep: @Sendable (TimeInterval) async throws -> Void
    /// Исправления слишком большого запроса внутри хода (max_tokens).
    /// Экземпляр принадлежит одному ходу: движок вызывает `stream`
    /// последовательно, поэтому гонки нет (strict concurrency модуля выключен).
    private let fixes: RequestParameterFixes
    private let requestSettings: DirectRotatingRequestSettings?
    private let diagnostics: StreamDiagnostics.Sink
    /// Модель, ответившая на прошлый запрос хода (п. 1.8): следующий запрос
    /// считает смену от неё, так что возврат на приоритетную виден в чате.
    private let lastTarget = Mutex<RotationTarget?>(nil)
    /// Display evidence for the same successful round; never consulted by the runner.
    private let lastVerifiedAnswer = Mutex<ModelAssignment?>(nil)

    package init(targets: [RotationTarget],
                 currentTargets: (@MainActor () -> [RotationTarget])? = nil,
                 authorizeTarget: (@MainActor @Sendable (RotationTarget) throws -> Void)? = nil,
                 onProviderHealth: (@MainActor @Sendable (ProviderHealthReport) -> Void)? = nil,
                 usageRecorder: DirectAttemptUsageRecorder? = nil,
                 ordinaryCompaction: OrdinaryDirectCompactionSession? = nil,
                 session: URLSession? = nil,
                 requestSettings: DirectRotatingRequestSettings? = nil,
                 diagnostics: StreamDiagnostics.Sink = .live,
                 retryNow: RetryNowSignal? = nil,
                 consoleSessionID: String? = nil,
                 console: ChatConsole? = nil,
                 silenceMinutes: Int = 10,
                 silenceClock: StreamSilenceClock = .live,
                 reconnectSignal: StreamReconnectSignal? = nil,
                 onSilence: (@MainActor (String?) -> Void)? = nil,
                 onSilenceCard: (@MainActor (String) -> Void)? = nil,
                 advisor: ((RotationTarget, String) async -> RotationAdvice?)? = nil,
                 onSwitch: ((RotationTarget, RotationTarget, RotationSwitchReason) -> Void)? = nil,
                 fallbackTransport: DirectChatTransport = URLSessionDirectChatTransport(),
                 quotaGate: QuotaGate? = nil,
                 cooldowns: ModelCooldownStore = ModelCooldownStore(),
                 rotationNow: @escaping @Sendable () -> Date = { Date() },
                 rotationSleep: @escaping @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep) {
        self.targets = targets
        self.currentTargets = currentTargets
        self.authorizeTarget = authorizeTarget
        self.onProviderHealth = onProviderHealth
        self.usageRecorder = usageRecorder
        self.ordinaryCompaction = ordinaryCompaction
        self.session = session
        self.requestSettings = requestSettings
        self.diagnostics = diagnostics
        self.fixes = RequestParameterFixes(defaults: requestSettings?.defaults ?? .standard,
                                           providers: requestSettings?.providers)
        self.retryNow = retryNow
        self.consoleSessionID = consoleSessionID
        self.console = console
        self.silenceMinutes = silenceMinutes
        self.silenceClock = silenceClock
        self.reconnectSignal = reconnectSignal
        self.onSilence = onSilence
        self.onSilenceCard = onSilenceCard
        self.advisor = advisor
        self.onSwitch = onSwitch
        self.fallbackTransport = fallbackTransport
        self.quotaGate = quotaGate
        self.cooldowns = cooldowns
        self.rotationNow = rotationNow
        self.rotationSleep = rotationSleep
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
        DirectTransportAttempt.events { continuation in
            try await self.run(request: request, continuation: continuation)
        }
    }

    /// - Input: запрос и поток событий.
    /// - Output: финальный результат последней попытки.
    /// - What: выбор режима повторов и прогон ротации.
    /// - Dependencies: `RequestRetryPolicy`, `ModelRotationRunner`.
    private func run(request: TurnRequest,
                     continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) async throws -> DirectChatResult {
        if ordinaryCompaction != nil, request.ordinaryIteration == .confirmedOutputContinuation {
            // The previous actually dispatched target owns this tail. Do not
            // silently restart the partially answered request on another model.
            guard let target = lastTarget.withLock({ $0 }) else { throw DirectStreamPartialReplyInterrupted() }
            let result = try await attempt(target: target, request: request, continuation: continuation)
            recordSuccessful(result, target: target, continuation: continuation)
            return result
        }
        // Keep the captured primary. The backup list can change even during a solo retry.
        var runner = ModelRotationRunner(targets: targets, store: cooldowns,
                                         now: rotationNow, sleep: rotationSleep)
        runner.currentTargets = currentTargets
        runner.onSingleRetry = { notice in
            if !notice.isCountdown {
                continuation.yield(.retryWaiting(attempt: notice.nextAttempt,
                                                 until: notice.now.addingTimeInterval(notice.delaySeconds)))
            }
            continuation.yield(.notice("⚠︎ " + notice.text))
        }
        runner.retryNow = retryNow
        if ordinaryCompaction == nil {
            runner.reduceRequest = { [fixes] target in fixes.reduce(model: target.model) }
        }
        runner.advisor = advisor
        runner.previous = lastTarget.withLock { $0 }
        let report: (RotationEvent) -> Void = { event in
            switch event {
            case .waiting(let until):
                continuation.yield(.retryWaiting(attempt: nil, until: until))
            case .retrying(_, let attempt, let delay, _):
                continuation.yield(.retryWaiting(attempt: attempt, until: self.rotationNow().addingTimeInterval(delay)))
            default:
                break
            }
            continuation.yield(.notice(Self.note(for: event, now: self.rotationNow())))
            if case .switched(let from, let to, let reason) = event {
                self.onSwitch?(from, to, reason)
            }
        }
        let outcome = try await runner.run(onEvent: report, onCountdown: { event in
            continuation.yield(.notice(Self.note(for: event, now: self.rotationNow())))
        }, operation: { target in
            try await self.attempt(target: target, request: request, continuation: continuation)
        })
        recordSuccessful(outcome.value, target: outcome.target, continuation: continuation)
        return outcome.value
    }

    /// - Input: actual successful physical route result and engine sink.
    /// - Output: last target and explicit verified answer origin.
    /// - What: record only clean terminal assignment; tail uses the actual prior target.
    /// - Dependencies: mutex state and TransportEvent.repairResponseOrigin.
    private func recordSuccessful(_ result: DirectChatResult, target: RotationTarget,
                                  continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) {
        lastTarget.withLock { $0 = target }
        let verified = result.wireEvidence == .cleanTerminal
            ? ModelAssignment(providerID: target.providerID, modelID: target.model) : nil
        lastVerifiedAnswer.withLock { $0 = verified }
        if let verified {
            continuation.yield(.repairResponseOrigin(
                ToolCallRepairSource(providerID: verified.providerID, modelID: verified.modelID)))
        }
    }

    /// - Input: цель, запрос и поток событий.
    /// - Output: результат одного раунда.
    /// - What: стримит текст/reasoning/usage/вызовы; при отказе SSE-эндпоинта
    ///   повторяет запрос одноразовым completion.
    /// - Dependencies: DirectTransportAttempt, ProviderHealthLogic.
    private func attempt(target: RotationTarget,
                         request: TurnRequest,
                         continuation: AsyncThrowingStream<TransportEvent, Error>.Continuation) async throws -> DirectChatResult {
        // Only this scope knows which provider actually handled the request,
        // including fallback, a failed primary and the successful backup.
        // A quota wait, a retry or a late route change can reorder actual POSTs.
        // Only successful dispatch authorization supplies a timestamp.
        let dispatch = Mutex<ContinuousClock.Instant?>(nil)
        do {
            var attempt = DirectTransportAttempt(
                baseURL: target.baseURL, apiKey: target.apiKey, providerID: target.providerID,
                model: target.model, parameters: fixes.parameters(for: target.model),
                session: session, quotaGate: quotaGate, fallbackTransport: fallbackTransport,
                silenceClock: silenceClock, silenceMinutes: silenceMinutes,
                reconnectSignal: reconnectSignal, retryNow: retryNow,
                consoleSessionID: consoleSessionID, console: console,
                onSilence: onSilence, onSilenceCard: onSilenceCard)
            if let authorizeTarget {
                attempt.authorizeDispatch = { try authorizeTarget(target) }
            }
            attempt.reportDispatch = { instant in dispatch.withLock { $0 = instant } }
            attempt.usageRecorder = usageRecorder
            attempt.ordinaryCompaction = ordinaryCompaction
            // Both stream and fallback retain this API request's shared settings owner.
            attempt.ordinaryQuotaProviders = requestSettings?.providers
            attempt.ordinaryQuotaDefaults = requestSettings?.defaults
            attempt.diagnostics = diagnostics
            let result = try await attempt.send(request, to: continuation)
            if !Task.isCancelled, let dispatchedAt = dispatch.withLock({ $0 }) {
                let state = result.reportedProviderError.map {
                    ProviderHealthLogic.classify(providerError: $0, now: rotationNow())
                } ?? .ok
                await onProviderHealth?(ProviderHealthReport(
                    providerID: target.providerID, state: state, dispatchedAt: dispatchedAt))
            }
            return result
        } catch {
            if !Task.isCancelled, RequestRetryPolicy.isRetryable(error),
               let dispatchedAt = dispatch.withLock({ $0 }) {
                await onProviderHealth?(ProviderHealthReport(
                    providerID: target.providerID,
                    state: ProviderHealthLogic.classify(error: error, now: rotationNow()),
                    dispatchedAt: dispatchedAt))
            }
            throw error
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
