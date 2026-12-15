import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие InternalModelStore/Resolver/Runner + LocalProviderKind/Config
/// (basicAuthHeader) + CustomModelListLogic.mergedModels — включая крайние
/// случаи и падающие ветки.
@MainActor
@Suite("Internal models — хранилище, роутер, раннер, local-провайдеры")
struct InternalModelStoreTests {

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "internal-model-tests-\(UUID().uuidString)")!
    }

    private func ref(_ p: String = "p1", _ m: String = "m1") -> InternalModelRef {
        InternalModelRef(providerID: p, modelID: m)
    }

    private func customProvider(
        id: String = "custom-1",
        name: String = "Custom",
        baseURL: String = "https://api.example.com/v1",
        apiKey: String = "",
        isEnabled: Bool = true,
        models: [String] = ["model-a", "model-b"],
        customModels: [String] = [],
        hiddenModels: [String] = []
    ) -> CustomProvider {
        CustomProvider(id: id, name: name, type: .openAI, baseURL: baseURL,
                       apiKey: apiKey, isEnabled: isEnabled, models: models,
                       customModels: customModels, hiddenModels: hiddenModels)
    }

    private func localProvider(
        id: String = "local-1",
        kind: LocalProviderKind,
        name: String? = nil,
        isEnabled: Bool = true,
        models: [String] = ["local-a"],
        username: String = "",
        openCodeProviderID: String = "opencode"
    ) -> LocalProviderConfig {
        LocalProviderConfig(id: id, kind: kind, name: name, host: "127.0.0.1", port: kind.defaultPort,
                            isEnabled: isEnabled, models: models,
                            username: username, openCodeProviderID: openCodeProviderID)
    }

    private func serverProvider(id: String = "srv-1", name: String = "Srv", models: [String] = ["srv-a"]) -> MimoProviderResponse {
        MimoProviderResponse(
            id: id,
            name: name,
            models: Dictionary(uniqueKeysWithValues: models.map { ($0, MimoProviderModel(id: $0)) })
        )
    }

    // MARK: - InternalModelRef

    @Test("InternalModelRef.id — провайдер::модель")
    func refID() {
        #expect(ref("p", "m").id == "p::m")
    }

    // MARK: - InternalModelStore

    @Test("init без данных — пустой список")
    func storeStartsEmpty() {
        let s = InternalModelStore(defaults: makeDefaults())
        #expect(s.models.isEmpty)
    }

    @Test("init восстанавливает сохранённые модели")
    func storeRestoresSavedData() {
        let d = makeDefaults()
        let s1 = InternalModelStore(defaults: d)
        s1.add(ref("p1", "m1"))
        s1.add(ref("p2", "m2"))
        let s2 = InternalModelStore(defaults: d)
        #expect(s2.models == [ref("p1", "m1"), ref("p2", "m2")])
    }

    @Test("contains true/false")
    func storeContains() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref())
        #expect(s.contains(ref()))
        #expect(!s.contains(ref("x", "y")))
    }

    @Test("add дубля не добавляет")
    func storeAddDeduplicates() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref())
        s.add(ref())
        #expect(s.models.count == 1)
    }

    @Test("remove убирает только совпадающий ref")
    func storeRemove() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref())
        s.add(ref("p2", "m2"))
        s.remove(ref())
        #expect(s.models == [ref("p2", "m2")])
    }

    @Test("move меняет местами в пределах списка")
    func storeMoveWithinBounds() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref("a", "1"))
        s.add(ref("b", "2"))
        s.add(ref("c", "3"))
        s.move(ref("a", "1"), offset: 2)
        // Реализация move — swapAt(исходная, целевая): a↔c → [c, b, a].
        #expect(s.models == [ref("c", "3"), ref("b", "2"), ref("a", "1")])
    }

    @Test("move за пределы списка не меняет состояние")
    func storeMoveOutOfBoundsKeepsState() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref("a", "1"))
        s.add(ref("b", "2"))
        s.move(ref("a", "1"), offset: 5)
        #expect(s.models == [ref("a", "1"), ref("b", "2")])
        s.move(ref("b", "2"), offset: -5)
        #expect(s.models == [ref("a", "1"), ref("b", "2")])
    }

    @Test("move для отсутствующего ref — без изменений")
    func storeMoveMissingRef() {
        let s = InternalModelStore(defaults: makeDefaults())
        s.add(ref("a", "1"))
        s.move(ref("nope", "x"), offset: 1)
        #expect(s.models == [ref("a", "1")])
    }

    @Test("replaceAll заменяет список и персистит")
    func storeReplaceAll() {
        let d = makeDefaults()
        let s = InternalModelStore(defaults: d)
        s.add(ref("a", "1"))
        s.replaceAll([ref("x", "y")])
        #expect(s.models == [ref("x", "y")])
        #expect(InternalModelStore(defaults: d).models == [ref("x", "y")])
    }

    // MARK: - InternalModelResolver.customProviders

    @Test("customProviders декодирует из UserDefaults")
    func customsDecode() {
        let d = makeDefaults()
        let p = customProvider()
        let data = try! JSONEncoder().encode([p])
        d.set(data, forKey: InternalModelResolver.customProvidersKey)
        let decoded = InternalModelResolver.customProviders(defaults: d)
        #expect(decoded.count == 1)
        #expect(decoded[0].id == p.id)
        #expect(decoded[0].name == p.name)
        #expect(decoded[0].baseURL == p.baseURL)
        #expect(decoded[0].isEnabled)
    }

    @Test("customProviders без данных — пусто")
    func customsEmpty() {
        #expect(InternalModelResolver.customProviders(defaults: makeDefaults()).isEmpty)
    }

    // MARK: - InternalModelResolver.route

    @Test("route: включённый custom с ключом → openAICompatible с ключом")
    func routeCustomWithKey() {
        let p = customProvider(apiKey: "sk-secret")
        let r = InternalModelResolver.route(for: ref(p.id, "m"), customProviders: [p], localProviders: [], serverProviders: [])
        #expect(r == .openAICompatible(baseURL: p.baseURL, apiKey: "sk-secret", model: "m"))
    }

    @Test("route: включённый custom с пустым ключом → apiKey nil")
    func routeCustomEmptyKey() {
        let p = customProvider(apiKey: "   ")
        let r = InternalModelResolver.route(for: ref(p.id, "m"), customProviders: [p], localProviders: [], serverProviders: [])
        #expect(r == .openAICompatible(baseURL: p.baseURL, apiKey: nil, model: "m"))
    }

    @Test("route: выключённый custom игнорируется → nil")
    func routeDisabledCustomIgnored() {
        let p = customProvider(isEnabled: false)
        #expect(InternalModelResolver.route(for: ref(p.id, "m"), customProviders: [p], localProviders: [], serverProviders: []) == nil)
    }

    @Test("route: local ollama → openAICompatible /v1")
    func routeLocalOllama() {
        let l = localProvider(kind: .ollama)
        let r = InternalModelResolver.route(for: ref(l.id, "m"), customProviders: [], localProviders: [l], serverProviders: [])
        #expect(r == .openAICompatible(baseURL: "http://127.0.0.1:11434/v1", apiKey: nil, model: "m"))
    }

    @Test("route: local strata → openAICompatible /v1")
    func routeLocalStrata() {
        let l = localProvider(kind: .strata)
        let r = InternalModelResolver.route(for: ref(l.id, "m"), customProviders: [], localProviders: [l], serverProviders: [])
        #expect(r == .openAICompatible(baseURL: "http://127.0.0.1:8399/v1", apiKey: nil, model: "m"))
    }

    @Test("route: local openCode → openCodeServe")
    func routeLocalOpenCode() {
        let l = localProvider(kind: .openCode, openCodeProviderID: "myoc")
        let r = InternalModelResolver.route(for: ref(l.id, "m"), customProviders: [], localProviders: [l], serverProviders: [])
        #expect(r == .openCodeServe(baseURL: "http://127.0.0.1:4096", headers: [:], providerID: "myoc", model: "m"))
    }

    @Test("route: server-провайдер → openCodeServe")
    func routeServer() {
        let s = serverProvider()
        let r = InternalModelResolver.route(for: ref(s.id, "srv-a"), customProviders: [], localProviders: [], serverProviders: [s], serverBaseURL: "http://server")
        #expect(r == .openCodeServe(baseURL: "http://server", headers: [:], providerID: s.id, model: "srv-a"))
    }

    @Test("route: ничего не найдено → nil")
    func routeMissReturnsNil() {
        #expect(InternalModelResolver.route(for: ref("ghost", "m"), customProviders: [], localProviders: [], serverProviders: []) == nil)
    }

    // MARK: - InternalModelResolver.availableModels

    @Test("availableModels собирает custom+local+server, дедуплицирует и сортирует")
    func availableModelsMergesAndDeduplicates() {
        let custom = customProvider(models: ["z-model", "a-model"])
        let local = localProvider(kind: .ollama, models: ["m1", "m1", "m0"])
        let server = serverProvider(models: ["s2", "s1"])
        let refs = InternalModelResolver.availableModels(customProviders: [custom], localProviders: [local], serverProviders: [server])
        let ids = refs.map(\.id)
        #expect(ids.firstIndex(of: "custom-1::a-model") != nil)
        #expect(ids.firstIndex(of: "custom-1::z-model") != nil)
        #expect(ids.firstIndex(of: "local-1::m0") != nil)
        #expect(ids.firstIndex(of: "local-1::m1") != nil)
        #expect(ids.firstIndex(of: "srv-1::s1") != nil)
        #expect(ids.firstIndex(of: "srv-1::s2") != nil)
        #expect(Set(ids).count == ids.count, "дубликаты должны быть устранены")
    }

    @Test("availableModels пропускает выключённых провайдеров")
    func availableModelsSkipsDisabled() {
        let custom = customProvider(isEnabled: false, models: ["m"])
        let local = localProvider(kind: .ollama, isEnabled: false)
        let refs = InternalModelResolver.availableModels(customProviders: [custom], localProviders: [local], serverProviders: [])
        #expect(refs.isEmpty)
    }

    // MARK: - InternalModelResolver.displayName

    @Test("displayName: custom/local/server/fallback")
    func displayNamePrecedence() {
        let custom = customProvider(id: "c", name: "MyCustom")
        let local = localProvider(id: "l", kind: .ollama, name: "MyLocal")
        let server = serverProvider(id: "s", name: "MyServer")
        #expect(InternalModelResolver.displayName(for: ref("c", "m"), customProviders: [custom], localProviders: [local], serverProviders: [server]) == "MyCustom")
        #expect(InternalModelResolver.displayName(for: ref("l", "m"), customProviders: [], localProviders: [local], serverProviders: [server]) == "MyLocal")
        #expect(InternalModelResolver.displayName(for: ref("s", "m"), customProviders: [], localProviders: [], serverProviders: [server]) == "MyServer")
        #expect(InternalModelResolver.displayName(for: ref("unk", "m"), customProviders: [], localProviders: [], serverProviders: []) == "unk")
    }

    // MARK: - InternalModelRunner.complete

    @Test("complete с пустым списком — NoModelError")
    func completeEmptyStoreThrows() async {
        let store = InternalModelStore(defaults: makeDefaults())
        await #expect(throws: InternalModelRunner.NoModelError.self) {
            _ = try await InternalModelRunner.complete(messages: [], store: store)
        }
    }

    @Test("complete когда ни один маршрут не доступен — NoModelError (без сети)")
    func completeNoRouteThrows() async {
        let store = InternalModelStore(defaults: makeDefaults())
        store.add(ref("ghost", "m"))
        await #expect(throws: InternalModelRunner.NoModelError.self) {
            _ = try await InternalModelRunner.complete(messages: [], store: store)
        }
    }

    // MARK: - LocalProviderKind

    @Test("LocalProviderKind — id/displayName/icon/healthPath/defaultPort")
    func providerKinds() {
        #expect(LocalProviderKind.ollama.id == "ollama")
        #expect(LocalProviderKind.ollama.displayName == "Ollama")
        #expect(LocalProviderKind.ollama.healthPath == "/api/tags")
        #expect(LocalProviderKind.ollama.defaultPort == 11434)
        #expect(LocalProviderKind.openCode.displayName == "OpenCode")
        #expect(LocalProviderKind.openCode.healthPath == "/global/health")
        #expect(LocalProviderKind.openCode.defaultPort == 4096)
        #expect(LocalProviderKind.strata.displayName == "STRATA")
        #expect(LocalProviderKind.strata.healthPath == "/v1/models")
        #expect(LocalProviderKind.strata.defaultPort == 8399)
        #expect(!LocalProviderKind.ollama.icon.isEmpty)
    }

    // MARK: - LocalProviderConfig

    @Test("LocalProviderConfig — базовые свойства")
    func localProviderProperties() {
        let l = localProvider(kind: .ollama, name: "  ")
        #expect(l.serveBaseURL == "http://127.0.0.1:11434")
        #expect(l.apiBaseURL == l.serveBaseURL)
        #expect(l.healthURL == "http://127.0.0.1:11434/api/tags")
        #expect(l.displayName == "Ollama", "пустое имя → имя вида")
        #expect(l.passwordStoreIdentifier == "local-provider-password-local-1")
    }

    @Test("basicAuthHeader — пустой пароль → nil; с паролем → Basic")
    func basicAuthHeaderCases() {
        #expect(LocalProviderConfig.basicAuthHeader(username: "u", password: "") == nil)
        let header = LocalProviderConfig.basicAuthHeader(username: "user", password: "pass")
        let expected = "Basic " + Data("user:pass".utf8).base64EncodedString()
        #expect(header == expected)
    }

    @Test("LocalProviderConfig декодируется с дефолтами")
    func localProviderDecodeDefaults() throws {
        let json = """
        {"id":"l1","kind":"openCode","host":"127.0.0.1","port":4096,"isEnabled":true,"models":["m"],"username":"u"}
        """
        let l = try JSONDecoder().decode(LocalProviderConfig.self, from: Data(json.utf8))
        #expect(l.openCodeProviderID == "opencode")
        #expect(l.name == nil)
    }

    // MARK: - CustomModelListLogic.mergedModels

    @Test("mergedModels — объединение, дедуп, фильтр hidden, сортировка")
    func mergedModelsCases() {
        var p = customProvider(customModels: ["manual-z", "manual-a"], hiddenModels: ["dead"])
        let merged = CustomModelListLogic.mergedModels(provider: p, discovered: ["b", "a", "b", "dead", ""])
        #expect(merged == ["a", "b", "manual-a", "manual-z"])
        p.hiddenModels = ["a"]
        let merged2 = CustomModelListLogic.mergedModels(provider: p, discovered: ["a", "b"])
        // hidden фильтрует только discovered; ручные модели остаются.
        #expect(merged2 == ["b", "manual-a", "manual-z"])
    }
}
