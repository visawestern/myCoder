import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер строки локального провайдера в богатом состоянии: включённый с
/// моделями и ключом, выключенный, пустой список моделей, с именем
/// пользователя.
///
/// Входы: `LocalProviderConfig` в памяти (сеть не используется) и
/// `NSHostingView`. Выходы: исполненные `body`-цепочки строки в двух темах и
/// двух размерах.
@MainActor
@Suite("Рендер: строка локального провайдера", .serialized)
struct LocalProviderRowRenderTests {

    private func makeState() -> AppState {
        let state = AppState(defaults: UserDefaults(suiteName: "local-row-\(UUID().uuidString)")!)
        state.selectedProviderID = "l1"
        state.selectedModel = "qwen3"
        return state
    }

    private func config(
        kind: LocalProviderKind = .ollama,
        models: [String] = ["qwen3", "qwen2"],
        username: String = "",
        isEnabled: Bool = true,
        name: String? = nil
    ) -> LocalProviderConfig {
        LocalProviderConfig(id: "l1", kind: kind, name: name,
                            host: "127.0.0.1", port: 11434, isEnabled: isEnabled,
                            models: models, username: username)
    }

    /// Callback'и строки: сохранение, переключение, выбор модели, пароль.
    private func renderRow(_ config: LocalProviderConfig, state: AppState) {
        ViewSmokeHarness.renderStandalone(
            LocalProviderRow(config: config, onRemove: {}, onToggle: { _ in },
                             onSelect: { _ in },
                             onUpdate: { _ in },
                             onPassword: { _, _ in })
                .environmentObject(state))
    }

    @Test("LocalProviderRow: включённый провайдер с моделями")
    func enabledRow() {
        renderRow(config(), state: makeState())
    }

    @Test("LocalProviderRow: выключенный и с пользовательским именем")
    func disabledAndNamedRow() {
        renderRow(config(isEnabled: false), state: makeState())
        renderRow(config(name: "Мой Ollama"), state: makeState())
    }

    @Test("LocalProviderRow: без моделей и с именем пользователя")
    func emptyModelsAndUsernameRow() {
        renderRow(config(models: []), state: makeState())
        renderRow(config(username: "admin"), state: makeState())
        // OpenCode-провайдер с именем пользователя и моделями.
        renderRow(config(kind: .openCode, models: ["opencode"],
                         username: "tester"), state: makeState())
        // STRATA — третий вид провайдера.
        renderRow(config(kind: .strata, models: ["strata-1"]),
                  state: makeState())
    }

    @Test("LocalProviderRow: не выбранный провайдер — иная ветка")
    func unselectedRow() {
        let state = makeState()
        state.selectedProviderID = "other"
        renderRow(config(), state: state)
    }
}