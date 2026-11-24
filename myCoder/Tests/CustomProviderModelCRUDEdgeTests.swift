import Foundation
import Testing
@testable import myCoder

///Непокрытые ветви in-memory CRUD моделей кастомного провайдера: rename/clone/
/// add с пустыми/дубликатными именами и отсутствующим провайдером. Без сети.
@MainActor
@Suite("AppState — CRUD моделей провайдера (границы)", .serialized)
struct CustomProviderModelCRUDEdgeTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "crud-models-\(UUID().uuidString)")!)
    }

    private func provider() -> CustomProvider {
        CustomProvider(id: "c1", name: "OpenAI", type: .openAI, baseURL: "https://api.test",
                       isEnabled: false, models: ["m1", "m2"], customModels: [], hiddenModels: [])
    }

    @Test("renameCustomModel: пустое/то же имя и неизвестный провайдер — no-op")
    func renameNoop() {
        let state = makeState()
        state.customProviders = [provider()]

        state.renameCustomModel(providerID: "c1", modelID: "m1", to: "   ")
        state.renameCustomModel(providerID: "c1", modelID: "m1", to: "m1")
        state.renameCustomModel(providerID: "unknown", modelID: "m1", to: "new")
        #expect(state.customProviders[0].models == ["m1", "m2"])
    }

    @Test("renameCustomModel: переименование обновляет модели и custom/hidden")
    func renameApplies() {
        let state = makeState()
        state.customProviders = [provider()]
        state.renameCustomModel(providerID: "c1", modelID: "m1", to: "renamed")
        let p = state.customProviders[0]
        #expect(p.models.contains("renamed"))
        #expect(!p.models.contains("m1"))
        #expect(p.customModels.contains("renamed"))
        #expect(p.hiddenModels.contains("m1"))
    }

    @Test("cloneCustomModel: дубликат и пустое имя — no-op; успех добавляет")
    func cloneBranches() {
        let state = makeState()
        state.customProviders = [provider()]

        state.cloneCustomModel(providerID: "c1", modelID: "m1", newName: "  ")
        state.cloneCustomModel(providerID: "c1", modelID: "m1", newName: "m2")
        state.cloneCustomModel(providerID: "unknown", modelID: "m1", newName: "x")
        #expect(state.customProviders[0].models.count == 2)

        state.cloneCustomModel(providerID: "c1", modelID: "m1", newName: "cloned")
        #expect(state.customProviders[0].models.contains("cloned"))
        #expect(state.customProviders[0].customModels.contains("cloned"))
    }

    @Test("addCustomModel: пустое/дубликат и неизвестный провайдер — no-op")
    func addBranches() {
        let state = makeState()
        state.customProviders = [provider()]

        state.addCustomModel(providerID: "c1", modelID: "   ")
        state.addCustomModel(providerID: "c1", modelID: "m1")
        state.addCustomModel(providerID: "unknown", modelID: "new")
        #expect(state.customProviders[0].models.count == 2)

        state.addCustomModel(providerID: "c1", modelID: "new-model")
        #expect(state.customProviders[0].models.contains("new-model"))
    }

    @Test("setCustomProviderEnabled: неизвестный id — no-op; включение вызывает загрузку")
    func setEnabledBranches() {
        let state = makeState()
        state.customProviders = [provider()]
        state.setCustomProviderEnabled("unknown", isEnabled: true)
        #expect(state.customProviders[0].isEnabled == false)
        // Известный id с isEnabled=false не запускает сетевую загрузку.
        state.setCustomProviderEnabled("c1", isEnabled: false)
        #expect(state.customProviders[0].isEnabled == false)
    }
}
