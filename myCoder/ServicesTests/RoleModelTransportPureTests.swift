import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые хелперы RoleModelTransport: карта доступных моделей и политика
/// изображений. Изолированный UserDefaults для web-конфигов, без сети.
@Suite("RoleModelTransport — чистые функции")
struct RoleModelTransportPureTests {

    private func context(
        custom: [CustomProvider] = [],
        local: [LocalProviderConfig] = [],
        server: [MimoProviderResponse] = [],
        webIDs: [String] = []
    ) -> RoleTransportContext {
        RoleTransportContext(
            customProviders: custom,
            localProviders: local,
            serverProviders: server,
            serverConnected: false,
            webProviderIDs: webIDs,
            serverPort: 0,
            agentMode: .build
        )
    }

    @Test("availableModels: пустой контекст → пустая карта")
    func emptyContext() {
        #expect(RoleTransportResolver.availableModels(context: context()).isEmpty)
    }

    @Test("RoutedImagesPolicy.canCarryImages: transports")
    func imagesPolicy() {
        #expect(RoutedImagesPolicy.canCarryImages(.openAICompatible(baseURL: "x", apiKey: nil, model: "m")))
        #expect(!RoutedImagesPolicy.canCarryImages(.openCodeServe(baseURL: "x", headers: [:], providerID: "p", model: "m")))
        #expect(RoutedImagesPolicy.canCarryImages(.mimoServe(model: "m", providerID: "p")))
        #expect(RoutedImagesPolicy.canCarryImages(.acp(baseURL: "x", apiKey: "k", model: "m")))
        #expect(!RoutedImagesPolicy.canCarryImages(.webUnsupported(configID: "w")))
        #expect(!RoutedImagesPolicy.canCarryImages(.unresolved))
    }
}
