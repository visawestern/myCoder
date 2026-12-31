import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport
import MyCoderStorageTestSupport

/// Покрытие управления своими провайдерами (`AppState+CustomProviders`):
/// добавление/обновление/удаление/включение, переименование и клонирование
/// моделей, пользовательские модели и сообщения загрузки.
///
/// Входы: `AppState` в изолированном доме UserDefaults; URL провайдеров
/// указывает на закрытый порт (быстрый отказ вместо ожидания сети).
/// Выходы: проверенное состояние `customProviders` и побочные эффекты
/// (выбор модели, скрытые/ручные списки).
@MainActor
@Suite("AppState — свои провайдеры", .serialized)
struct AppStateCustomProvidersTests {

    private func makeState() throws -> AppState {
        let credentials = try OwnedProviderCredentialFixture()
        return AppState(defaults: TestDefaults("custom-providers"), databaseBridge: credentials.bridge)
    }

    private func makeProvider(
        id: String = "c1",
        name: String = "OpenAI",
        models: [String] = ["gpt-4o", "gpt-4o-mini"],
        isEnabled: Bool = false
    ) -> CustomProvider {
        CustomProvider(id: id, name: name, type: .openAI,
                       baseURL: "http://127.0.0.1:1", isEnabled: isEnabled,
                       models: models)
    }

    // MARK: - добавление и обновление

    @Test("addCustomProvider: новый провайдер и обновление по тому же id")
    func addCustomProvider() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1", name: "First"))
        #expect(state.customProviders.count == 1)
        #expect(state.customProviders.first?.name == "First")

        // Тот же id — обновление, не дубль.
        state.addCustomProvider(makeProvider(id: "c1", name: "Renamed"))
        #expect(state.customProviders.count == 1)
        #expect(state.customProviders.first?.name == "Renamed")
    }

    @Test("updateCustomProvider: обновление и неизвестный id")
    func updateCustomProvider() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1", name: "OpenAI"))
        state.updateCustomProvider(makeProvider(id: "c1", name: "OpenAI v2"))
        #expect(state.customProviders.first?.name == "OpenAI v2")

        // Неизвестный id — изменение игнорируется.
        state.updateCustomProvider(makeProvider(id: "nope", name: "Ghost"))
        #expect(state.customProviders.count == 1)
    }

    @Test("removeCustomProvider: удаление и очистка ключа")
    func removeCustomProvider() throws {
        let state = try makeState()
        state.saveProviderAPIKey(providerId: "c1", apiKey: "owned-first-fixture-key")
        state.saveProviderAPIKey(providerId: "c2", apiKey: "owned-second-fixture-key")
        state.addCustomProvider(makeProvider(id: "c1"))
        state.addCustomProvider(makeProvider(id: "c2", name: "Second"))
        #expect(state.getProviderAPIKey(providerId: "c1") == "owned-first-fixture-key")
        state.removeCustomProvider(
            CustomProvider(id: "c1", name: "OpenAI", type: .openAI, baseURL: "http://x"))
        #expect(state.customProviders.map(\.id) == ["c2"])
        #expect(state.getProviderAPIKey(providerId: "c1") == nil)
        #expect(state.getProviderAPIKey(providerId: "c2") == "owned-second-fixture-key")
    }

    @Test("setCustomProviderEnabled: вкл/выкл и неизвестный id")
    func setCustomProviderEnabled() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))
        state.setCustomProviderEnabled("c1", isEnabled: false)
        #expect(state.customProviders.first?.isEnabled == false)

        // Неизвестный id — no-op без падения.
        state.setCustomProviderEnabled("nope", isEnabled: true)
        #expect(state.customProviders.map(\.id) == ["c1"])

        // Выключение включённого провайдера.
        state.customProviders[0].isEnabled = true
        state.setCustomProviderEnabled("c1", isEnabled: false)
        #expect(!state.customProviders[0].isEnabled)
    }

    // MARK: - модели

    @Test("renameCustomModel: успех, отказы и перенос выбора")
    func renameCustomModel() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))
        state.selectedProviderID = "c1"
        state.selectedModel = "gpt-4o"

        state.renameCustomModel(providerID: "c1", modelID: "gpt-4o", to: "gpt-4.1")
        let provider = state.customProviders.first
        #expect(provider?.models.contains("gpt-4.1") == true)
        #expect(provider?.models.contains("gpt-4o") == false)
        #expect(provider?.hiddenModels.contains("gpt-4o") == true)
        #expect(provider?.customModels.contains("gpt-4.1") == true)
        // Выбор переехает на новое имя.
        #expect(state.selectedModel == "gpt-4.1")

        // Пустое имя и совпадение со старым — отказ.
        state.renameCustomModel(providerID: "c1", modelID: "gpt-4.1", to: "  ")
        #expect(state.customProviders.first?.models.contains("gpt-4.1") == true)
        state.renameCustomModel(providerID: "c1", modelID: "gpt-4.1", to: "gpt-4.1")
        #expect(state.customProviders.first?.models.contains("gpt-4.1") == true)

        // Неизвестный провайдер — отказ.
        state.renameCustomModel(providerID: "nope", modelID: "x", to: "y")
        #expect(state.customProviders.count == 1)
    }

    @Test("renameCustomModel: пробелы обрезаются")
    func renameCustomModelTrimmed() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))
        state.renameCustomModel(providerID: "c1", modelID: "gpt-4o", to: "  gpt-4.1  ")
        #expect(state.customProviders.first?.models.contains("gpt-4.1") == true)
    }

    @Test("cloneCustomModel: клон, дубликат и отказы")
    func cloneCustomModel() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))

        state.cloneCustomModel(providerID: "c1", modelID: "gpt-4o", newName: "gpt-4o-copy")
        #expect(state.customProviders.first?.models.contains("gpt-4o-copy") == true)
        #expect(state.customProviders.first?.customModels.contains("gpt-4o-copy") == true)

        // Дубль — отказ.
        let before = state.customProviders.first?.models.count ?? 0
        state.cloneCustomModel(providerID: "c1", modelID: "gpt-4o", newName: "gpt-4o-copy")
        #expect(state.customProviders.first?.models.count == before)

        // Пустое имя / совпадение с оригиналом / неизвестный провайдер — отказ.
        state.cloneCustomModel(providerID: "c1", modelID: "gpt-4o", newName: "   ")
        state.cloneCustomModel(providerID: "c1", modelID: "gpt-4o", newName: "gpt-4o")
        state.cloneCustomModel(providerID: "nope", modelID: "x", newName: "y")
        #expect(state.customProviders.first?.models.count == before)
    }

    @Test("addCustomModel: новая, дубль и отказы")
    func addCustomModel() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))

        state.addCustomModel(providerID: "c1", modelID: "my-model")
        #expect(state.customProviders.first?.models.contains("my-model") == true)

        let count = state.customProviders.first?.models.count ?? 0
        state.addCustomModel(providerID: "c1", modelID: "my-model")
        #expect(state.customProviders.first?.models.count == count)

        state.addCustomModel(providerID: "c1", modelID: "   ")
        state.addCustomModel(providerID: "nope", modelID: "x")
        #expect(state.customProviders.first?.models.count == count)
    }

    @Test("removeModel: удаление и неизвестная цель")
    func removeModel() throws {
        let state = try makeState()
        state.addCustomProvider(makeProvider(id: "c1"))
        state.removeModel("gpt-4o", from: "c1")
        #expect(state.customProviders.first?.models == ["gpt-4o-mini"])
        state.removeModel("gpt-4o", from: "nope")
        #expect(state.customProviders.count == 1)
    }

    @Test("providerModelLoadMessage: при отсутствии сообщения — nil")
    func providerModelLoadMessage() throws {
        let state = try makeState()
        #expect(state.providerModelLoadMessage(for: "c1") == nil)
    }
}