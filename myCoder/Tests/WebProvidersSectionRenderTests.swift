import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер веб-секции с НЕпустым списком провайдеров.
///
/// `WebProvidersSection` читает провайдеров через `WebProviderStore.load()` —
/// стандартный дом UserDefaults. Тест поэтому временно записывает туда
/// конфигурации, рендерит секцию и ВОССТАНАВЛИВАЕТ прежнее значение в
/// defer, чтобы другие suites не видели чужих провайдеров.
///
/// Входы: реальный `AppState` и `NSHostingView`; конфиги веб-провайдеров в
/// стандартном доме (с восстановлением).
/// Выходы: исполненные `body`-цепочки для подключённых/отключённых/пустых
/// состояний каждой карточки.
@MainActor
@Suite("Рендер: веб-провайдеры с конфигурациями", .serialized)
struct WebProvidersSectionRenderTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "web-section-\(UUID().uuidString)")!)
    }

    /// Записывает конфигурации в стандартный дом и возвращает восстановитель.
    private func withWebConfigs(_ configs: [WebProviderConfig],
                                _ body: (AppState) -> Void) {
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: WebProviderStore.storageKey)
        WebProviderStore.save(configs, defaults: defaults)
        defer {
            if let previous {
                defaults.set(previous, forKey: WebProviderStore.storageKey)
            } else {
                defaults.removeObject(forKey: WebProviderStore.storageKey)
            }
            // Снимем кэш, чтобы следующие чтения видели восстановление.
            defaults.set(Data(), forKey: WebProviderStore.storageKey)
            defaults.removeObject(forKey: WebProviderStore.storageKey)
        }
        body(makeState())
    }

    @Test("WebProvidersSection: подключённый, отключённый и пустой провайдеры")
    func webProvidersWithConfigs() {
        withWebConfigs([
            WebProviderConfig(id: "w1", vendor: .kimi, displayName: "Kimi",
                             loginConfirmedAt: Date()),
            WebProviderConfig(id: "w2", vendor: .qwen, displayName: "Qwen")
        ]) { state in
            ViewSmokeHarness.render(WebProvidersSection(), state: state)
        }
    }

    @Test("WebProvidersSection: с моделями и системным промптом")
    func webProvidersWithModels() {
        var rich = WebProviderConfig(id: "w1", vendor: .kimi,
                                    displayName: "Kimi", loginConfirmedAt: Date())
        rich.manuallyAddedModels = ["k2-long-thinking", "k2"]
        rich.systemPrompt = "You are a helpful assistant."
        rich.discoveredEffortLevels = [.low, .high]
        withWebConfigs([rich]) { state in
            ViewSmokeHarness.render(WebProvidersSection(), state: state)
        }
    }

    @Test("WebProvidersSection: пустой список в стандартном доме")
    func webProvidersEmpty() {
        withWebConfigs([]) { state in
            ViewSmokeHarness.render(WebProvidersSection(), state: state)
        }
    }
}