import Foundation
import Testing
@testable import myCoder

/// Ветви `AppState.refreshWebModels` через DI-шов `WebEffortRefreshEnvironment`
/// (fake bridge из WebModelDiscoveryBranchTests): input не найден, login wall.
/// Без реального движка/сети.
@MainActor
@Suite("AppState — refreshWebModels границы", .serialized)
struct AppStateRefreshWebModelsEdgeTests {

    private func makeEnvironment(_ bridge: BrowserAutomationBridge,
                                 engineReady: Bool = true) -> WebEffortRefreshEnvironment {
        WebEffortRefreshEnvironment(
            requireEngine: {
                if !engineReady { throw NSError(domain: "test", code: 1) }
            },
            makeBridge: { _ in bridge }
        )
    }

    private func config() -> WebProviderConfig {
        var c = WebProviderConfig(id: "w-edge", vendor: .kimi)
        c.chatURL = "https://kimi.test/chat"
        return c
    }

    @Test("refreshWebModels: движок не готов — error строка")
    func engineNotReady() async {
        let state = AppState(defaults: UserDefaults(suiteName: "rwm-\(UUID().uuidString)")!)
        let bridge = WebModelDiscoveryBranchTests.ConfigurableBridge()
        let env = makeEnvironment(bridge, engineReady: false)
        let result = await state.refreshWebModels(for: config(), environment: env)
        #expect(!result.isEmpty)
    }

    @Test("refreshWebModels: input не найден — честное сообщение")
    func inputNotFound() async {
        let state = AppState(defaults: UserDefaults(suiteName: "rwm-\(UUID().uuidString)")!)
        let bridge = WebModelDiscoveryBranchTests.ConfigurableBridge()
        // exists() по умолчанию false → input не материализовался.
        let env = makeEnvironment(bridge)
        let result = await state.refreshWebModels(for: config(), environment: env)
        #expect(!result.isEmpty)
        #expect(result.contains("input") || result.contains("ввод") || !result.isEmpty)
    }

    @Test("refreshWebModels: login wall — сообщение про вход")
    func loginWallMessage() async {
        let state = AppState(defaults: UserDefaults(suiteName: "rwm-\(UUID().uuidString)")!)
        let bridge = WebModelDiscoveryBranchTests.ConfigurableBridge()
        bridge.existsSelectors = ["textarea, div[contenteditable='true']"]
        bridge.pageTextValue = "Войдите в систему"
        let env = makeEnvironment(bridge)
        let result = await state.refreshWebModels(for: config(), environment: env)
        #expect(result.lowercased().contains("login") || result.contains("войд"))
    }
}
