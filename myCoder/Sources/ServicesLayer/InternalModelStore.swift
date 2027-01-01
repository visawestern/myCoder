import Foundation
import Observation
import MyCoderCore
import MyCoderStorage

/// One provider/model pair assigned to myCoder's background work.
package struct InternalModelRef: Codable, Equatable, Hashable, Identifiable, Sendable {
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
/// Список хранится в настройках (`UserDefaults`); экземпляр приложения —
/// в `AppEnvironment` (книга, п. 3.4), вызовы внутренней модели читают
/// сохранённый список свежим экземпляром. `@Observable`: вью, прочитавшая
/// список, перерисуется при его смене.
@Observable
package final class InternalModelStore {

    private static let storageKey = "com.mycoder.internalModels"
    private let defaults: UserDefaults?

    package private(set) var models: [InternalModelRef]
    @ObservationIgnored package private(set) var authorityRevision = UUID()

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([InternalModelRef].self, from: data) {
            models = decoded
        } else {
            models = []
        }
    }

    /// - Input: the explicitly owned initial model list.
    /// - Output: a standalone model store with no ambient preference lookup.
    /// - What: keeps the same mutations and revision fencing in memory; never persists.
    /// - Dependencies: none.
    package init(inMemory models: [InternalModelRef]) {
        defaults = nil
        self.models = models
    }

    /// - Input: ссылка.
    /// - Output: true, если модель в списке.
    /// - What: проверяет `models`.
    /// - Dependencies: `models`.
    package func contains(_ ref: InternalModelRef) -> Bool {
        models.contains(ref)
    }

    /// - Input: ссылка.
    /// - Output: нет.
    /// - What: добавляет без дублей и сохраняет.
    /// - Dependencies: `contains`, `persist`.
    package func add(_ ref: InternalModelRef) {
        guard !contains(ref) else { return }
        models.append(ref)
        persist()
    }

    /// - Input: ссылка.
    /// - Output: нет.
    /// - What: удаляет все совпадения и сохраняет.
    /// - Dependencies: `persist`.
    package func remove(_ ref: InternalModelRef) {
        models.removeAll { $0 == ref }
        persist()
    }

    /// - Input: ссылка и смещение.
    /// - Output: нет.
    /// - What: меняет местами с соседом, если индекс валиден, и сохраняет.
    /// - Dependencies: `models`, `persist`.
    package func move(_ ref: InternalModelRef, offset: Int) {
        guard let index = models.firstIndex(of: ref) else { return }
        let target = index + offset
        guard models.indices.contains(target) else { return }
        models.swapAt(index, target)
        persist()
    }

    /// - Input: ссылки.
    /// - Output: нет.
    /// - What: заменяет список и сохраняет.
    /// - Dependencies: `persist`.
    package func replaceAll(_ refs: [InternalModelRef]) {
        models = refs
        persist()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: always renews authority; persists only to an explicitly owned defaults store.
    /// - Dependencies: `storageKey`, `JSONEncoder`.
    private func persist() {
        authorityRevision = UUID()
        if let defaults, let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Resolves an internal model reference to the same direct transports the
/// spec planner already uses. Web, ACP and MiMo Serve providers are excluded:
/// they cannot run a background turn without opening a visible chat session.
package enum InternalModelResolver {
    package static let customProvidersKey = "com.mycoder.customProviders"

    /// - Input: defaults.
    /// - Output: кастомные провайдеры или [].
    /// - What: декодирует JSON по ключу.
    /// - Dependencies: `customProvidersKey`, `JSONDecoder`.
    package static func customProviders(defaults: UserDefaults = .standard) -> [CustomProvider] {
        CustomProviderCatalogStore.load(defaults: defaults)
    }

    /// - Input: ссылка и опциональные каталоги провайдеров.
    /// - Output: маршрут планировщика или nil.
    /// - What: определяет тип провайдера и собирает SpecPlannerRoute.
    /// - Dependencies: `CustomProvider`, `LocalProviderConfig`, `MimoProviderResponse`, `SpecPlannerRoute`.
    package static func route(for ref: InternalModelRef,
                      customProviders: [CustomProvider]? = nil,
                      localProviders: [LocalProviderConfig]? = nil,
                      serverProviders: [MimoProviderResponse]? = nil,
                      serverBaseURL: String? = nil,
                      credentialLookup: ((CustomProvider) -> String?)? = nil) -> SpecPlannerRoute? {
        let customs = customProviders ?? Self.customProviders()
        let locals = localProviders ?? LocalProviderLogic.load()
        guard !RetiredProviderSelection.matches(ref.providerID, custom: customs, local: locals) else { return nil }
        if let custom = customs.first(where: { $0.id == ref.providerID && $0.isEnabled }) {
            let credential: String?
            if let credentialLookup { credential = credentialLookup(custom) }
            else { credential = custom.getSecureAPIKey() }
            let key = credential?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .openAICompatible(
                baseURL: custom.baseURL,
                apiKey: (key?.isEmpty == false) ? key : nil,
                model: ref.modelID,
                providerID: ref.providerID
            )
        }

        if let local = locals.first(where: { $0.id == ref.providerID && $0.isEnabled && $0.kind.supportsDirectAPI }) {
            return .openAICompatible(baseURL: "\(local.apiBaseURL)/v1", apiKey: nil, model: ref.modelID, providerID: ref.providerID)
        }
        return nil
    }

    /// - Input: каталоги провайдеров.
    /// - Output: доступные ссылки моделей без дублей.
    /// - What: перечисляет только настроенные прямые маршруты, исключая устаревшие ссылки.
    /// - Dependencies: `InternalModelRef`, `append`.
    package static func availableModels(customProviders: [CustomProvider],
                                localProviders: [LocalProviderConfig],
                                serverProviders: [MimoProviderResponse]? = nil) -> [InternalModelRef] {
        var refs: [InternalModelRef] = []
        var seen = Set<InternalModelRef>()
        /// - Input: ссылка на модель.
        /// - Output: нет.
        /// - What: добавляет без дублей.
        /// - Dependencies: `seen`, `refs`.
        func append(_ ref: InternalModelRef) {
            guard !RetiredProviderSelection.matches(ref.providerID, custom: customProviders, local: localProviders)
            else { return }
            if seen.insert(ref).inserted { refs.append(ref) }
        }
        for custom in customProviders where custom.isEnabled && custom.type.supportsDirectAPI {
            for model in custom.models.sorted() {
                append(InternalModelRef(providerID: custom.id, modelID: model))
            }
        }
        for local in localProviders where local.isEnabled && local.kind.supportsDirectAPI {
            for model in local.models.sorted() {
                append(InternalModelRef(providerID: local.id, modelID: model))
            }
        }
        return refs
    }

    /// - Input: ссылка и каталоги.
    /// - Output: человекочитаемое имя.
    /// - What: ищет провайдера и модель по источникам.
    /// - Dependencies: `InternalModelRef`.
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
                                 store: InternalModelStore = InternalModelStore(),
                                 timeout: TimeInterval? = 600,
                                 answerTimeout: TimeInterval = noAnswerTimeout,
                                 rounds: Int = defaultRounds,
                                 roundDelay: TimeInterval = 2,
                                 completer: Completer? = nil,
                                 routeResolver: RouteResolver? = nil,
                                 onAttempt: (@Sendable (InternalModelRef, Int) -> Void)? = nil,
                                 onStream: StreamObserver? = nil,
                                 admitDispatch: (@Sendable () async -> Bool)? = nil)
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
                // The selected internal model may fail and advance through
                // several physical routes inside one logical planner request.
                // Revalidate the actual persisted owner before every one.
                if let admitDispatch {
                    guard await admitDispatch(), !Task.isCancelled else { throw CancellationError() }
                }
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
                         store: InternalModelStore = InternalModelStore(),
                         timeout: TimeInterval? = 600,
                         rounds: Int = defaultRounds,
                         roundDelay: TimeInterval = 2,
                         completer: Completer? = nil,
                         routeResolver: RouteResolver? = nil,
                         admitDispatch: (@Sendable () async -> Bool)? = nil) async throws -> String {
        try await completeDetailed(messages: messages,
                                   store: store,
                                   timeout: timeout,
                                   rounds: rounds,
                                   roundDelay: roundDelay,
                                   completer: completer,
                                   routeResolver: routeResolver,
                                   admitDispatch: admitDispatch).text
    }

    /// Потолок ПОДРЯД идущих непригодных ответов внутренней модели (директива
    /// владельца 2026-12-11): пустой или непарсящийся ответ — повод переспросить
    /// с напоминанием формата. После этого числа пропускаем оценку. Ошибки провайдера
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
                         retryNow: RetryNowSignal? = nil,
                         onStatus: ((RetryNotice) async -> Void)? = nil,
                         operation: () async throws -> String,
                         accept: (String) -> Bool) async -> String? {
        for _ in 0..<max(1, maxAttempts) {
            do {
                let answer: String? = try await RequestRetryPolicy.withRetries(
                    retryNow: retryNow, sleep: sleep, onStatus: onStatus
                ) {
                    do { return try await operation() }
                    catch is NoModelError { return nil } // Ошибку конфигурации повтор не исправит.
                }
                guard !Task.isCancelled, let answer else { return nil }
                if !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   accept(answer) { return answer }
            } catch {
                // withRetries пробрасывает отмену запроса или ожидания.
                return nil
            }
        }
        return nil
    }
}

/// Для двух проверок после хода. Ошибки сети не расходуют бюджет ответов с неверным форматом.
package struct InternalReviewRetries {
    package init(sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
                 retryNow: RetryNowSignal? = nil,
                 onStatus: ((RetryNotice) async -> Void)? = nil) {
        self.sleep = sleep
        self.retryNow = retryNow
        self.onStatus = onStatus
    }

    package let sleep: @Sendable (TimeInterval) async throws -> Void
    package let retryNow: RetryNowSignal?
    package let onStatus: ((RetryNotice) async -> Void)?

    /// - Input: исходная инструкция, вызов модели и проверка формата.
    /// - Output: пригодный ответ или nil при отмене, отсутствии модели и после десяти отказов разбора.
    /// - What: после ошибки формата добавляет одно напоминание, не накапливая копии в контексте.
    /// - Dependencies: InternalModelRunner.retrying.
    package func review(prompt: String,
                        complete: (String) async throws -> String,
                        accept: (String) -> Bool) async -> String? {
        var current = prompt
        return await InternalModelRunner.retrying(
            sleep: sleep, retryNow: retryNow, onStatus: onStatus,
            operation: {
                let answer = try await complete(current)
                current = prompt + "\n\nReturn only valid JSON matching the required schema, without Markdown or extra text."
                return answer
            }, accept: accept)
    }
}
