import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `RoleTransportResolver.availableModels`: карта моделей из
/// локальных/custom/серверных провайдеров и отключённые провайдеры. Чистая
/// логика над каталогом, без сети/UI.
@Suite("Резолвер ролей — доступные модели")
struct RoleTransportResolverEdgeTests {

    private func context(
        local: [LocalProviderConfig] = [],
        custom: [CustomProvider] = [],
        server: [MimoProviderResponse] = [],
        serverConnected: Bool = false,
        webIDs: [String] = []
    ) -> RoleTransportContext {
        RoleTransportContext(
            customProviders: custom,
            localProviders: local,
            serverProviders: server,
            serverConnected: serverConnected,
            webProviderIDs: webIDs,
            serverPort: 8765,
            agentMode: .build
        )
    }

    @Test("availableModels: локальные провайдеры дают список моделей")
    func localProviderModels() {
        let local = LocalProviderConfig(id: "ollama-1", kind: .ollama,
                                        models: ["llama3", "qwen"])
        let disabled = LocalProviderConfig(id: "off", kind: .strata,
                                           isEnabled: false, models: ["should-not-appear"])
        let map = RoleTransportResolver.availableModels(
            context: context(local: [local, disabled]))
        #expect(map["ollama-1"] == ["llama3", "qwen"])
        #expect(map["off"] == nil)
    }

    @Test("availableModels: custom-провайдеры сортируют модели")
    func customProviderModels() {
        let custom = CustomProvider(name: "Cloud", type: .openAI,
                                    baseURL: "https://api.test",
                                    models: ["zeta", "alpha"])
        let disabled = CustomProvider(name: "Off", type: .openAI,
                                      baseURL: "https://off.test",
                                      isEnabled: false, models: ["x"])
        let map = RoleTransportResolver.availableModels(
            context: context(custom: [custom, disabled]))
        #expect(map[custom.id] == ["alpha", "zeta"])
        #expect(map[disabled.id] == nil)
    }

    @Test("availableModels: серверные провайдеры дают отсортированные ключи моделей")
    func serverProviderModels() {
        let server = MimoProviderResponse(
            id: "srv", name: "Serve",
            models: [
                "b": MimoProviderModel(id: "b", name: nil, status: nil, providerID: nil, capabilities: nil, variants: nil),
                "a": MimoProviderModel(id: "a", name: nil, status: nil, providerID: nil, capabilities: nil, variants: nil)
            ]
        )
        let map = RoleTransportResolver.availableModels(
            context: context(server: [server], serverConnected: true))
        #expect(map["srv"] == ["a", "b"])
    }

    @Test("availableModels: пустой контекст → пустая карта")
    func emptyContext() {
        #expect(RoleTransportResolver.availableModels(context: context()).isEmpty)
    }
}
