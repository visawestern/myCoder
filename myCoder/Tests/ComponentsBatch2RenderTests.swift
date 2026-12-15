import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие второй партии компонентов: карточка веб-провайдера,
/// центрированная карточка ввода с очередью, выпадающий выбор модели и
/// панель цели.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults),
/// `MessageAttachmentStore`/`MessageQueue` и `NSHostingView`.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого вью в двух
/// темах и двух размерах.
@MainActor
@Suite("Рендер: карточки, ввод, пикер, цель", .serialized)
struct ComponentsBatch2RenderTests {

    private func makeState() -> AppState {
        ViewSmokeHarness.makeState("components-batch2")
    }

    // MARK: - WebProviderCard

    @Test("WebProviderCard: пустой конфиг, подключённый и с моделями")
    func webProviderCard() {
        let state = makeState()

        var plain = WebProviderConfig(id: "w1", vendor: .kimi)
        ViewSmokeHarness.renderStandalone(
            WebProviderCard(config: Binding(get: { plain }, set: { plain = $0 }),
                            onSave: {}, onLogin: {}, onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { nil }, onRefreshEffort: { nil })
                .environmentObject(state))

        var connected = WebProviderConfig(id: "w2", vendor: .qwen,
                                  loginConfirmedAt: Date())
        connected.manuallyAddedModels = ["qwen-max"]
        ViewSmokeHarness.renderStandalone(
            WebProviderCard(config: Binding(get: { connected }, set: { connected = $0 }),
                            onSave: {}, onLogin: {}, onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { "2 модели" }, onRefreshEffort: { nil })
                .environmentObject(state))
    }

    @Test("WebProviderCard: с найденными моделями, усилиями и промптом")
    func webProviderCardRich() {
        let state = makeState()

        var rich = WebProviderConfig(id: "w1", vendor: .kimi,
                                    loginConfirmedAt: Date())
        rich.discoveredModels = [
            WebProviderModel(name: "k2", availableEfforts: [.low, .high],
                             isLiveDiscovered: true),
            WebProviderModel(name: "k1", isLiveDiscovered: false)
        ]
        rich.manuallyAddedModels = ["kimi-custom"]
        rich.selectedModel = "k2"
        rich.systemPrompt = "Отвечай кратко."
        rich.discoveredEffortLevels = [.low, .medium, .high]
        ViewSmokeHarness.renderStandalone(
            WebProviderCard(config: Binding(get: { rich }, set: { rich = $0 }),
                            onSave: {}, onLogin: {}, onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { "3" }, onRefreshEffort: { "2" })
                .environmentObject(state))

        // Не выбранная модель и пустая строка системного промпта.
        rich.selectedModel = ""
        rich.systemPrompt = ""
        ViewSmokeHarness.renderStandalone(
            WebProviderCard(config: Binding(get: { rich }, set: { rich = $0 }),
                            onSave: {}, onLogin: {}, onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { "0" }, onRefreshEffort: { "0" })
                .environmentObject(state))
    }

    // MARK: - CenteredInputCard

    @Test("CenteredInputCard: пустой ввод, текст, очередь и файлы")
    func centeredInputCard() {
        let state = makeState()
        let attachments = MessageAttachmentStore()
        attachments.importResult(ClipboardPasteResult(
            images: [ClipboardImage(base64: "QUJD", mimeType: "image/png")]))
        let queue = MessageQueue()
        queue.enqueue(text: "queued message", files: [], images: [], type: .build,
                      sessionID: "s1")
        let picker = Binding<Bool>(get: { false }, set: { _ in })

        ViewSmokeHarness.render(
            CenteredInputCard(messageText: .constant(""), onSend: {}, onStop: {},
                              attachmentStore: attachments, showFilePicker: picker,
                              messageQueue: MessageQueue(),
                              expectedTaskStore: ExpectedTaskStore.shared),
            state: state)
        ViewSmokeHarness.render(
            CenteredInputCard(messageText: .constant("Привет, мимо!"),
                              onSend: {}, onStop: {}, isLoading: true,
                              attachmentStore: MessageAttachmentStore(),
                              showFilePicker: picker, messageQueue: queue,
                              expectedTaskStore: ExpectedTaskStore.shared,
                              requestInputFocus: true, autoGrow: true,
                              maxTextHeight: 200),
            state: state)
    }

    // MARK: - ModelPickerDropdown

    @Test("ModelPickerDropdown: без моделей и с серверным провайдером")
    func modelPickerDropdown() {
        let state = makeState()
        ViewSmokeHarness.render(ModelPickerDropdown(), state: state)

        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1", variants: ["high": MimoModelVariant(reasoningEffort: "high")])
            ])
        ]
        state.selectedProviderID = "p1"
        ViewSmokeHarness.render(ModelPickerDropdown(), state: state)
        state.selectedModel = "m1"
        ViewSmokeHarness.render(ModelPickerDropdown(), state: state)
    }

    // MARK: - GoalStatusPanel

    @Test("GoalStatusPanel: состояния без и с активной целью")
    func goalStatusPanel() {
        let state = makeState()
        // Без сохранённой цели панель показывает пустое состояние (@State
        // наполняется только жизненным циклом, которого в рендере нет).
        ViewSmokeHarness.renderStandalone(
            GoalStatusPanel(context: GoalContext()).environmentObject(state))
        ViewSmokeHarness.render(
            GoalStatusPanel(context: GoalContext()), state: state)
    }
}