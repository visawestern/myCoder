import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Эффективный лимит вывода модели (книга, п. 1.1)")
struct ModelParameterResolverTests {

    private func provider(_ id: String, models: [String], defaultMax: Int = 0, discovered: [String: Int] = [:]) -> CustomProvider {
        CustomProvider(
            id: id, name: "P-\(id)", type: .openAI, baseURL: "https://example.test/v1",
            models: models, defaultMaxTokens: defaultMax, discoveredMaxOutputTokens: discovered
        )
    }

    @Test("Явный maxTokens модели главнее лимита провайдера")
    func explicitWins() throws {
        let suite = "resolver-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ModelCallParametersStore.set(ModelCallParameters(maxTokens: 700), for: "m1", defaults: defaults)
        let params = ModelParameterResolver.parameters(
            for: "m1", defaults: defaults,
            providers: [provider("p1", models: ["m1"], defaultMax: 4096, discovered: ["m1": 8192])])
        #expect(params.maxTokens == 700)
    }

    @Test("Лимит из /models важнее дефолта провайдера")
    func discoveredBeatsProviderDefault() throws {
        let suite = "resolver-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let params = ModelParameterResolver.parameters(
            for: "m2", defaults: defaults,
            providers: [provider("p1", models: ["m2"], defaultMax: 4096, discovered: ["m2": 8192])])
        #expect(params.maxTokens == 8192)
    }

    @Test("Без лимита в /models используется дефолт провайдера")
    func providerDefaultUsed() throws {
        let suite = "resolver-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let params = ModelParameterResolver.parameters(
            for: "m3", defaults: defaults,
            providers: [provider("p1", models: ["m3"], defaultMax: 4096)])
        #expect(params.maxTokens == 4096)
    }

    @Test("Чужая модель не получает дефолт чужого провайдера")
    func unrelatedModelUnaffected() throws {
        let suite = "resolver-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let params = ModelParameterResolver.parameters(
            for: "unknown", defaults: defaults,
            providers: [provider("p1", models: ["m3"], defaultMax: 4096)])
        #expect(params.maxTokens == nil)
    }
}
