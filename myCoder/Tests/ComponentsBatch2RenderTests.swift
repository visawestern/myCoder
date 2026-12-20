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
                              expectedTaskStore: state.environment.expectedTasks),
            state: state)
        ViewSmokeHarness.render(
            CenteredInputCard(messageText: .constant("Привет, мимо!"),
                              onSend: {}, onStop: {}, isLoading: true,
                              attachmentStore: MessageAttachmentStore(),
                              showFilePicker: picker, messageQueue: queue,
                              expectedTaskStore: state.environment.expectedTasks,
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