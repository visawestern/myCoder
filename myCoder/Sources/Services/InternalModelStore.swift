import Foundation
#if canImport(Combine)
import Combine
#endif

/// One provider/model pair assigned to myCoder's background work.
struct InternalModelRef: Codable, Equatable, Hashable, Identifiable {
    let providerID: String
    let modelID: String

    var id: String { "\(providerID)::\(modelID)" }
}

/// Ordered list of models used for internal requests. The list is the source
/// of truth: each model is tried in order, so a failed provider falls through
/// to the next assigned model instead of silently using a hardcoded default.
final class InternalModelStore: ObservableObject {
    static let shared = InternalModelStore()

    private static let storageKey = "com.mycoder.internalModels"
    private let defaults: UserDefaults

    @Published private(set) var models: [InternalModelRef]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([InternalModelRef].self, from: data) {
            models = decoded
        } else {
            models = []
        }
    }

    func contains(_ ref: InternalModelRef) -> Bool {
        models.contains(ref)
    }

    func add(_ ref: InternalModelRef) {
        guard !contains(ref) else { return }
        models.append(ref)
        persist()
    }

    func remove(_ ref: InternalModelRef) {
        models.removeAll { $0 == ref }
        persist()
    }

    func move(_ ref: InternalModelRef, offset: Int) {
        guard let index = models.firstIndex(of: ref) else { return }
        let target = index + offset
        guard models.indices.contains(target) else { return }
        models.swapAt(index, target)
        persist()
    }

    func replaceAll(_ refs: [InternalModelRef]) {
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
enum InternalModelResolver {
    static let customProvidersKey = "com.mycoder.customProviders"

    static func customProviders(defaults: UserDefaults = .standard) -> [CustomProvider] {
        guard let data = defaults.data(forKey: customProvidersKey),
              let providers = try? JSONDecoder().decode([CustomProvider].self, from: data) else {
            return []
        }
        return providers
    }

    static func route(for ref: InternalModelRef,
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

    static func availableModels(customProviders: [CustomProvider],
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

    static func displayName(for ref: InternalModelRef,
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
enum InternalModelRunner {
    struct NoModelError: LocalizedError {
        var errorDescription: String? {
            "No internal model is available. Add one in Settings → Providers → Internal models."
        }
    }

    /// DI-шов для тестов: подменяет Completer вместо реального провайдера.
    /// Дефолт nil сохраняет прод-поведение (реальный `LiveSpecCompletionProvider`).
    typealias Completer = @Sendable (SpecCompletionRequest) async throws -> String
    /// DI-шов для тестов: подменяет резолвер маршрута модели. Дефолт nil —
    /// реальный `InternalModelResolver.route` (прод-поведение не меняется).
    typealias RouteResolver = @Sendable (InternalModelRef) -> SpecPlannerRoute?

    /// `timeout` bounds a single call. `nil` removes the per-call timeout —
    /// used by the point planner, which applies only an OVERALL budget
    /// (`InternalContextPlanner.defaultBudget`) and retries a failed part
    /// instead of silently skipping it. Default `600` preserves prior behavior
    /// for other callers.
    static func complete(messages: [DirectChatMessage],
                         store: InternalModelStore = .shared,
                         timeout: TimeInterval? = 600,
                         completer: Completer? = nil,
                         routeResolver: RouteResolver? = nil) async throws -> String {
        let refs = store.models
        guard !refs.isEmpty else { throw NoModelError() }
        var lastError: Error?
        for ref in refs {
            let resolve = routeResolver ?? { (r: InternalModelRef) in InternalModelResolver.route(for: r) }
            guard let route = resolve(ref) else { continue }
            do {
                if let completer {
                    return try await completer(SpecCompletionRequest(route: route, messages: messages))
                }
                // nil means NO timeout: the transport waits until the model
                // answers or the connection itself fails (user directive
                // 2026-12-03). Any finite value bounds a single call.
                let effective = timeout ?? TimeInterval.infinity
                return try await LiveSpecCompletionProvider(timeout: effective).complete(
                    SpecCompletionRequest(route: route, messages: messages)
                )
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NoModelError()
    }

    /// Потолок повторов одного обращения к внутренней модели (директива
    /// владельца 2026-12-11): ошибка/пустой ответ — не приговор, а повод
    /// повторить; сдаёмся только после этого числа попыток.
    static let maxCompletionAttempts = 10

    /// Повторяет `operation`, пока ответ не пройдёт `accept` (непустой и
    /// пригодный вызывающему: парсится там, где нужен парсинг). Успех —
    /// первый принятый ответ; после `maxAttempts` безуспешных — nil
    /// (честный провал: вызывающий пишет об ошибке локальной модели
    /// пользователю, а не выдумывает результат).
    /// - Input: потолок попыток, операция обращения, предикат пригодности.
    /// - Output: первый принятый текст или nil после всех попыток.
    /// - What: общий цикл повторов для всех потребителей внутренней модели
    ///   (гейт качества, оценщик завершения, корректировка хода).
    /// - Dependencies: none (операция инжектится вызывающим).
    static func retrying(maxAttempts: Int = maxCompletionAttempts,
                         operation: () async throws -> String,
                         accept: (String) -> Bool) async -> String? {
        var attempt = 0
        while attempt < maxAttempts {
            // Отмена вызывающего — стоп (F-LLM-12): без этого после Stop
            // цикл долбил бы модель ещё девять раз в отменённой задаче.
            if Task.isCancelled { return nil }
            attempt += 1
            if let text = try? await operation(),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               accept(text) {
                return text
            }
        }
        return nil
    }
}
