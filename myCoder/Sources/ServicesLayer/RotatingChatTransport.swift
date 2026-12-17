import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging

/// Транспорт прямого хода с ротацией моделей (книга, п. 2.2/3.1): держит
/// цепочку моделей, повторы и переход на следующую при лимите, не завися
/// от SwiftUI. Один сетевой раунд стримит `DirectChatStreamer`, при отказе
/// SSE-эндпоинта (400/405/422/501) падает на одноразовый completion.
package final class RotatingChatTransport: ChatTransport {
    private let targets: [RotationTarget]
    private let session: URLSession?
    private let retryNow: RetryNowSignal?
    /// Часы тишины стрима (книга, п. 1.3): порог карточки и её действия.
    private let silenceMinutes: Int
    private let reconnectSignal: StreamReconnectSignal?
    private let onSilence: (@MainActor (String?) -> Void)?
    private let onSilenceCard: (@MainActor (String) -> Void)?
    /// Исправления слишком большого запроса внутри хода (max_tokens).
    private let fixes = RequestParameterFixes()

    package init(targets: [RotationTarget],
                 session: URLSession? = nil,
                 retryNow: RetryNowSignal? = nil,
                 silenceMinutes: Int = 10,
                 reconnectSignal: StreamReconnectSignal? = nil,
                 onSilence: (@MainActor (String?) -> Void)? = nil,
                 onSilenceCard: (@MainActor (String) -> Void)? = nil) {
        self.targets = targets
        self.session = session
        self.retryNow = retryNow
        self.silenceMinutes = silenceMinutes
        self.reconnectSignal = reconnectSignal
        self.onSilence = onSilence
        self.onSilenceCard = onSilenceCard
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
        guard targets.count > 1 else {
            let target = targets.first ?? RotationTarget(
                providerID: "", baseURL: "", apiKey: nil, model: request.model)
            return try await RequestRetryPolicy.withRetries(retryNow: retryNow, onRetry: { notice in
                continuation.yield(.notice("⚠︎ " + notice.text))
            }) {
                do {
                    return try await self.attempt(target: target, request: request, continuation: continuation)
                } catch {
                    if ModelRotationLogic.classify(error) == .oversizedRequest,
                       self.fixes.reduce(model: target.model) {
                        continuation.yield(.notice(Self.note(
                            for: .requestReduced(target: target))))
                    }
                    throw error
                }
            }
        }
        var runner = ModelRotationRunner(targets: targets)
        runner.retryNow = retryNow
        runner.reduceRequest = { [fixes] target in fixes.reduce(model: target.model) }
        let outcome = try await runner.run(onEvent: { event in
            continuation.yield(.notice(Self.note(for: event)))
        }, operation: { target in
            try await self.attempt(target: target, request: request, continuation: continuation)
        })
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
        let parameters = fixes.parameters(for: target.model)
        do {
            var lastReasoning = 0
            let result = try await DirectChatStreamer.stream(
                baseURL: target.baseURL,
                apiKey: target.apiKey,
                model: target.model,
                messages: request.messages,
                parameters: parameters,
                silenceMinutes: silenceMinutes,
                tools: request.tools,
                reconnectSignal: reconnectSignal,
                session: session,
                onNotice: { notice in continuation.yield(.notice(notice)) },
                onSilence: onSilence,
                onSilenceCard: onSilenceCard,
                onUpdate: { update in
                    continuation.yield(.text(update.content))
                    if update.reasoning.count > lastReasoning {
                        continuation.yield(.reasoning(
                            String(update.reasoning.dropFirst(lastReasoning))))
                        lastReasoning = update.reasoning.count
                    }
                    if let usage = update.usage { continuation.yield(.usage(usage)) }
                })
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
            return result
        } catch let error as DirectChatError {
            guard case .http(let status, _) = error,
                  [400, 405, 422, 501].contains(status) else { throw error }
            // Провайдер не умеет SSE: один обычный completion тем же телом.
            let fallback = try await DirectChatClient.send(
                baseURL: target.baseURL,
                apiKey: target.apiKey,
                model: target.model,
                messages: request.messages,
                parameters: parameters)
            continuation.yield(.text(fallback.content))
            if let usage = fallback.usage { continuation.yield(.usage(usage)) }
            return fallback
        }
    }

    /// - Input: событие ротации и «сейчас».
    /// - Output: строка для чата на языке интерфейса.
    /// - What: «модель X упёрлась в лимит, продолжаю на Y», ожидание проверки,
    ///   заявленный провайдером сброс (не используется), уменьшенный запрос,
    ///   повтор той же модели.
    /// - Dependencies: `L.t`, `ModelRotationLogic.humanDuration`.
    package static func note(for event: RotationEvent, now: Date = Date()) -> String {
        switch event {
        case .switched(let from, let to, let reason):
            let key: String
            switch reason {
            case .limit: key = "Model %@ hit its limit, continuing on %@"
            case .failing: key = "Model %@ keeps failing, continuing on %@"
            case .broken: key = "Model %@ refused the request, continuing on %@"
            }
            return L.t(key, from.model, to.model)
        case .waiting(let until):
            let formatter = DateFormatter()
            formatter.timeStyle = .medium
            return L.t("All models are unavailable, next check at %@", formatter.string(from: until))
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
