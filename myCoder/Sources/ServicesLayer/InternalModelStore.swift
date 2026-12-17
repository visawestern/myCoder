import Foundation
import MyCoderCore
import MyCoderStorage
#if canImport(Combine)
import Combine
#endif

/// One provider/model pair assigned to myCoder's background work.
package struct InternalModelRef: Codable, Equatable, Hashable, Identifiable {
    package let providerID: String
    package let modelID: String

    package init(providerID: String, modelID: String) {
        self.providerID = providerID
        self.modelID = modelID
    }

    package var id: String { "\(providerID)::\(modelID)" }
}

/// Ordered list of models used for internal requests. The list is the source
/// of truth: each model is tried in order, so a failed provider falls through
/// to the next assigned model instead of silently using a hardcoded default.
package final class InternalModelStore: ObservableObject {
    package static let shared = InternalModelStore()

    private static let storageKey = "com.mycoder.internalModels"
    private let defaults: UserDefaults

    @Published package private(set) var models: [InternalModelRef]

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([InternalModelRef].self, from: data) {
            models = decoded
        } else {
            models = []
        }
    }

    package func contains(_ ref: InternalModelRef) -> Bool {
        models.contains(ref)
    }

    package func add(_ ref: InternalModelRef) {
        guard !contains(ref) else { return }
        models.append(ref)
        persist()
    }

    package func remove(_ ref: InternalModelRef) {
        models.removeAll { $0 == ref }
        persist()
    }

    package func move(_ ref: InternalModelRef, offset: Int) {
        guard let index = models.firstIndex(of: ref) else { return }
        let target = index + offset
        guard models.indices.contains(target) else { return }
        models.swapAt(index, target)
        persist()
    }

    package func replaceAll(_ refs: [InternalModelRef]) {
        models = refs
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Resolves an internal model reference to the same direct transports the
/// spec planner already uses. Web, ACP and MiMo Serve providers are excluded:
/// they cannot run a background turn without opening a visible chat session.
package enum InternalModelResolver {
    package static let customProvidersKey = "com.mycoder.customProviders"

    package static func customProviders(defaults: UserDefaults = .standard) -> [CustomProvider] {
        guard let data = defaults.data(forKey: customProvidersKey),
              let providers = try? JSONDecoder().decode([CustomProvider].self, from: data) else {
            return []
        }
        return providers
    }

    package static func route(for ref: InternalModelRef,
                      customProviders: [CustomProvider]? = nil,
                      localProviders: [LocalProviderConfig]? = nil,
                      serverProviders: [MimoProviderResponse]? = nil,
                      serverBaseURL: String? = nil) -> SpecPlannerRoute? {
        let customs = customProviders ?? Self.customProviders()
        if let custom = customs.first(where: { $0.id == ref.providerID && $0.isEnabled }) {
            let key = custom.getSecureAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .openAICompatible(
                baseURL: custom.baseURL,
                apiKey: (key?.isEmpty == false) ? key : nil,
                model: ref.modelID
            )
        }

        let locals = localProviders ?? LocalProviderLogic.load()
        if let local = locals.first(where: { $0.id == ref.providerID && $0.isEnabled }) {
            switch local.kind {
            case .ollama, .strata:
                return .openAICompatible(
                    baseURL: "\(local.apiBaseURL)/v1",
                    apiKey: nil,
                    model: ref.modelID
                )
            case .openCode:
                return .openCodeServe(
                    baseURL: local.apiBaseURL,
                    headers: local.authHeaders(),
                    providerID: local.openCodeProviderID,
                    model: ref.modelID
                )
            }
        }

        // Server-provided models (OpenCode serve catalog, e.g. Google/Nvidia)
        // run through the same session REST API as the visible chat.
        let servers = serverProviders ?? ServerProviderCatalogStore.load()
        if servers.contains(where: { $0.id == ref.providerID }) {
            return .openCodeServe(
                baseURL: serverBaseURL ?? ServerProviderCatalogStore.serverBaseURL(),
                headers: [:],
                providerID: ref.providerID,
                model: ref.modelID
            )
        }
        return nil
    }

    package static func availableModels(customProviders: [CustomProvider],
                                localProviders: [LocalProviderConfig],
                                serverProviders: [MimoProviderResponse]? = nil) -> [InternalModelRef] {
        var refs: [InternalModelRef] = []
        var seen = Set<InternalModelRef>()
        func append(_ ref: InternalModelRef) {
            if seen.insert(ref).inserted { refs.append(ref) }
        }
        for custom in customProviders where custom.isEnabled {
            for model in custom.models.sorted() {
                append(InternalModelRef(providerID: custom.id, modelID: model))
            }
        }
        for local in localProviders where local.isEnabled {
            for model in local.models.sorted() {
                append(InternalModelRef(providerID: local.id, modelID: model))
            }
        }
        for server in serverProviders ?? ServerProviderCatalogStore.load() {
            for model in server.models.keys.sorted() {
                append(InternalModelRef(providerID: server.id, modelID: model))
            }
        }
        return refs
    }

    package static func displayName(for ref: InternalModelRef,
                            customProviders: [CustomProvider],
                            localProviders: [LocalProviderConfig],
                            serverProviders: [MimoProviderResponse]? = nil) -> String {
        if let custom = customProviders.first(where: { $0.id == ref.providerID }) {
            return custom.name
        }
        if let local = localProviders.first(where: { $0.id == ref.providerID }) {
            return local.displayName
        }
        if let server = (serverProviders ?? ServerProviderCatalogStore.load()).first(where: { $0.id == ref.providerID }) {
            return server.name
        }
        return ref.providerID
    }
}

/// Runs an internal completion through the ordered model list. Every model is
/// attempted until one succeeds; the last error is surfaced when all fail.
package enum InternalModelRunner {
    package struct NoModelError: LocalizedError {
        package init() {}

        package var errorDescription: String? {
            "No internal model is available. Add one in Settings → Providers → Internal models."
        }
    }

    /// DI-шов для тестов: подменяет Completer вместо реального провайдера.
    /// Дефолт nil сохраняет прод-поведение (реальный `LiveSpecCompletionProvider`).
    package typealias Completer = @Sendable (SpecCompletionRequest) async throws -> String
    /// DI-шов для тестов: подменяет резолвер маршрута модели. Дефолт nil —
    /// реальный `InternalModelResolver.route` (прод-поведение не меняется).
    package typealias RouteResolver = @Sendable (InternalModelRef) -> SpecPlannerRoute?
    /// Живой стрим ответа: какая модель сейчас пишет и что накопилось
    /// (рассуждение и текст). Для заметки оркестратора в чате.
    package typealias StreamObserver = @MainActor (InternalModelRef, DirectChatStreamUpdate) -> Void

    /// F6 (owner 2026-12-12, «если внутренняя модель не ответила — ретраи
    /// и автопереключение по списку моделей»): сколько секунд модель может
    /// молчать, прежде чем ход переключится на следующую модель списка.
    /// Это тишина в канале, а не общий потолок: модель, которая отвечает
    /// (или стримит), не обрывается.
    package static let noAnswerTimeout: TimeInterval = 300

    /// Сколько раз проходится весь список моделей, прежде чем сдаться.
    package static let defaultRounds = 2

    /// Один ответ внутренней модели с рассуждением и именем модели.
    package struct Completion: Equatable, Sendable {
        package let text: String
        package let reasoning: String?
        package let model: InternalModelRef

        package init(text: String, reasoning: String? = nil, model: InternalModelRef) {
            self.text = text
            self.reasoning = reasoning
            self.model = model
        }

    }

    /// Полный ответ с повторами и переключением моделей.
    ///
    /// - Input: сообщения, хранилище списка, общий `timeout` вызова (nil —
    ///   без общего потолка), `answerTimeout` — допустимая тишина модели,
    ///   `rounds` — проходов по списку, `roundDelay` — пауза между ними,
    ///   `onAttempt` — какая модель и какой проход сейчас пробуется,
    ///   `onStream` — живой стрим ответа (nil — запрос без стрима).
    /// - Output: первый непустой ответ с рассуждением и моделью.
    /// - What: модели пробуются по порядку списка; ошибка, молчание дольше
    ///   `answerTimeout` или пустой ответ — переход к следующей модели;
    ///   после всего списка — повторный проход. Отмена вызывающего — стоп.
    /// - Dependencies: `InternalModelResolver`, `LiveSpecCompletionProvider`.
    package static func completeDetailed(messages: [DirectChatMessage],
                                 store: InternalModelStore = .shared,
                                 timeout: TimeInterval? = 600,
                                 answerTimeout: TimeInterval = noAnswerTimeout,
                                 rounds: Int = defaultRounds,
                                 roundDelay: TimeInterval = 2,
                                 completer: Completer? = nil,
                                 routeResolver: RouteResolver? = nil,
                                 onAttempt: (@Sendable (InternalModelRef, Int) -> Void)? = nil,
                                 onStream: StreamObserver? = nil)
        async throws -> Completion {
        let refs = store.models
        guard !refs.isEmpty else { throw NoModelError() }
        let resolve = routeResolver ?? { (r: InternalModelRef) in InternalModelResolver.route(for: r) }
        var lastError: Error?
        for round in 1...max(1, rounds) {
            if round > 1, roundDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(roundDelay * 1_000_000_000))
            }
            for ref in refs {
                if Task.isCancelled { throw CancellationError() }
                guard let route = resolve(ref) else { continue }
                onAttempt?(ref, round)
                do {
                    let request = SpecCompletionRequest(route: route, messages: messages)
                    let answer: (content: String, reasoning: String?)
                    if let completer {
                        answer = (try await completer(request), nil)
                    } else {
                        // nil — без общего потолка (директива 2026-12-03),
                        // но тишина дольше `answerTimeout` = «не ответила».
                        let effective = timeout ?? TimeInterval.infinity
                        var observer: (@MainActor (DirectChatStreamUpdate) -> Void)?
                        if let onStream {
                            observer = { update in onStream(ref, update) }
                        }
                        answer = try await LiveSpecCompletionProvider(
                            timeout: effective,
                            idleTimeout: min(answerTimeout, effective),
                            onStream: observer
                        ).completeDetailed(request)
                    }
                    guard !answer.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        lastError = SpecPlannerServiceError.emptyResponse
                        continue
                    }
                    return Completion(text: answer.content, reasoning: answer.reasoning, model: ref)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                }
            }
        }
        throw lastError ?? NoModelError()
    }

    /// `timeout` bounds a single call. `nil` removes the overall per-call
    /// timeout (the point planner); silence longer than `answerTimeout`
    /// still switches to the next model (F6).
    /// - Input: messages, store, timeout and the DI seams.
    /// - Output: the first non-empty answer text.
    /// - What: thin wrapper over `completeDetailed`.
    /// - Dependencies: `completeDetailed`.
    package static func complete(messages: [DirectChatMessage],
                         store: InternalModelStore = .shared,
                         timeout: TimeInterval? = 600,
                         rounds: Int = defaultRounds,
                         roundDelay: TimeInterval = 2,
                         completer: Completer? = nil,
                         routeResolver: RouteResolver? = nil) async throws -> String {
        try await completeDetailed(messages: messages,
                                   store: store,
                                   timeout: timeout,
                                   rounds: rounds,
                                   roundDelay: roundDelay,
                                   completer: completer,
                                   routeResolver: routeResolver).text
    }

    /// Потолок ПОДРЯД идущих непригодных ответов внутренней модели (директива
    /// владельца 2026-12-11): пустой или непарсящийся ответ — повод переспросить
    /// с тем же запросом; сдаёмся только после этого числа. Ошибки провайдера
    /// (сеть, 5xx, лимит) сюда не входят: они повторяются бесконечно по
    /// политике п. 1.2 с паузой до 5 минут, пока не нажмут «Стоп».
    package static let maxCompletionAttempts = 10

    /// Повторяет `operation`, пока ответ не пройдёт `accept` (непустой и
    /// пригодный вызывающему: парсится там, где нужен парсинг).
    ///
    /// - Input: потолок непригодных ответов подряд, пауза (подменяется в
    ///   тестах), операция обращения, предикат пригодности.
    /// - Output: первый принятый текст; nil после потолка непригодных ответов
    ///   или отмены. Ошибка провайдера не завершает цикл: пауза растёт
    ///   5 → 10 → … → 300 с и держится на потолке.
    /// - What: общий цикл повторов для всех потребителей внутренней модели
    ///   (гейт качества, оценщик завершения, корректировка хода).
    /// - Dependencies: `RequestRetryPolicy`.
    package static func retrying(maxAttempts: Int = maxCompletionAttempts,
                         sleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
                         operation: () async throws -> String,
                         accept: (String) -> Bool) async -> String? {
        var unusable = 0
        var providerFailures = 0
        while true {
            // Отмена вызывающего — стоп (F-LLM-12): без этого после Stop
            // цикл долбил бы модель ещё девять раз в отменённой задаче.
            if Task.isCancelled { return nil }
            do {
                let text = try await operation()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   accept(text) {
                    return text
                }
                // Ответ пришёл, но непригоден: переспросить, после N подряд — честный nil.
                unusable += 1
                if unusable >= maxAttempts { return nil }
            } catch {
                if error is CancellationError { return nil }
                // Нет настроенной внутренней модели: ждать нечего, повтор
                // не поможет (ошибка конфигурации, а не провайдера).
                if error is NoModelError { return nil }
                providerFailures += 1
                let delay = RequestRetryPolicy.jittered(
                    RequestRetryPolicy.delayBeforeRetry(attempt: providerFailures),
                    unit: Double.random(in: -1...1))
                do {
                    try await sleep(delay)
                } catch {
                    return nil
                }
            }
        }
    }
}
