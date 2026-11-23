import Foundation
import Testing
@testable import myCoder

/// Покрытие `AppState.modelSwitchCompactionCandidates`: все три источника
/// каталогов (server / custom / local) с отключёнными провайдерами и моделями.
@MainActor
@Suite("AppState — кандидаты для смены модели")
struct ModelSwitchCandidatesCoverageTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "switch-candidates-\(UUID().uuidString)")!)
    }

    @Test("пустое состояние → пустой список кандидатов")
    func emptyState() {
        #expect(makeState().modelSwitchCompactionCandidates.isEmpty)
    }

    @Test("server-провайдер: модели попадают в кандидаты")
    func serverProviderCandidates() {
        let state = makeState()
        state.serverProviders = [
            MimoProviderResponse(
                id: "srv1", name: "Server",
                models: ["m1": MimoProviderModel(id: "m1", name: "M1")]
            )
        ]
        let candidates = state.modelSwitchCompactionCandidates
        #expect(candidates.count == 1)
        #expect(candidates.first?.providerID == "srv1")
        #expect(candidates.first?.id == "m1")
    }

    @Test("custom-провайдер: включённый даёт кандидатов, выключенный — нет")
    func customProviderCandidates() {
        let state = makeState()
        let enabled = CustomProvider(
            id: "c-on", name: "On", type: .openAI,
            baseURL: "http://127.0.0.1:1/v1", models: ["a", "b"]
        )
        let disabled = CustomProvider(
            id: "c-off", name: "Off", type: .openAI,
            baseURL: "http://127.0.0.1:1/v1", isEnabled: false, models: ["z"]
        )
        state.customProviders = [enabled, disabled]
        let ids = Set(state.modelSwitchCompactionCandidates.map(\.providerID))
        #expect(ids.contains("c-on"))
        #expect(!ids.contains("c-off"))
    }

    @Test("отключённая модель не попадает в кандидаты")
    func disabledModelFiltered() {
        let state = makeState()
        state.serverProviders = [
            MimoProviderResponse(
                id: "srv2", name: "Server",
                models: ["keep": MimoProviderModel(id: "keep", name: nil),
                         "drop": MimoProviderModel(id: "drop", name: nil)]
            )
        ]
        DisabledModelStore.setDisabled(true, providerID: "srv2", modelID: "drop", defaults: state.defaults)
        let ids = Set(state.modelSwitchCompactionCandidates.map(\.id))
        #expect(ids.contains("keep"))
        #expect(!ids.contains("drop"))
    }
}
