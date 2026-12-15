import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие отдельных компонент интерфейса: навигатор по вопросам,
/// карточка плана-вопроса, очередь сообщений, баннер сжатия контекста,
/// sci-fi тема визарда, встроенные редакторы и нижняя панель ввода.
@MainActor
@Suite("View smoke: компоненты интерфейса")
struct ComponentsSmokeTests {

    private func notice(_ phase: ModelSwitchCompactionNotice.Phase,
                        error: String? = nil) -> ModelSwitchCompactionNotice {
        ModelSwitchCompactionNotice(
            previousModel: "big-model", newModel: "small-model",
            usedTokens: 90_000, limitTokens: 32_000,
            phase: phase,
            alternatives: [ModelSwitchCompactionLogic.Candidate(
                id: "big-model", window: 200_000,
                providerID: "p1", providerName: "Provider")],
            summaryMessageID: nil, noticeMessageID: nil, error: error)
    }

    @Test("UserMessageNavigator: с записями и пустой")
    func userMessageNavigator() {
        let state = ViewSmokeHarness.makeState("navigator")
        let entries = [
            UserMessageIndexEntry(id: "m1", ordinal: 1, preview: "Первый вопрос"),
            UserMessageIndexEntry(id: "m2", ordinal: 2, preview: "Второй вопрос"),
            UserMessageIndexEntry(id: "m3", ordinal: 3, preview: "Третий вопрос"),
        ]
        ViewSmokeHarness.render(
            UserMessageNavigator(entries: entries, currentMessageID: "m2",
                                 onSelect: { _ in }),
            state: state, sizes: [CGSize(width: 120, height: 400)])
        ViewSmokeHarness.render(
            UserMessageNavigator(entries: [], currentMessageID: nil,
                                 onSelect: { _ in }),
            state: state, sizes: [CGSize(width: 120, height: 200)])
    }

    @Test("PlanQuestionCardView: один и несколько вопросов")
    func planQuestionCard() {
        let state = ViewSmokeHarness.makeState("plan-question")
        let single = PlanQuestion(
            id: "q1", header: "Выбор", prompt: "Какой вариант?",
            options: [
                PlanQuestionOption(id: "o1", label: "Первый", description: "описание"),
                PlanQuestionOption(id: "o2", label: "Второй", description: ""),
            ],
            allowsMultiple: false)
        ViewSmokeHarness.render(
            PlanQuestionCardView(questions: [single], onSubmit: { _ in }),
            state: state, sizes: [CGSize(width: 640, height: 420)])
        let multiple = PlanQuestion(
            id: "q2", header: "Несколько", prompt: "Выберите всё подходящее",
            options: [PlanQuestionOption(id: "o3", label: "A", description: "a")],
            allowsMultiple: true)
        ViewSmokeHarness.render(
            PlanQuestionCardView(questions: [single, multiple], onSubmit: { _ in }),
            state: state, sizes: [CGSize(width: 640, height: 600)])
    }

    @Test("PendingMessageCard: обычное и с файлами")
    func pendingMessageCard() {
        let state = ViewSmokeHarness.makeState("pending-card")
        let plain = QueuedMessage(text: "Очередное сообщение", files: [], images: [],
                                  type: .build, sessionID: "s1")
        ViewSmokeHarness.render(
            PendingMessageCard(queued: plain, index: 0,
                               onForceSend: {}, onEdit: {}, onCancel: {}),
            state: state, sizes: [CGSize(width: 600, height: 60)])
        let withFiles = QueuedMessage(
            text: "С файлом", files: [FileInfo(name: "A.swift", type: .swift)],
            images: [ClipboardImage(base64: "", mimeType: "image/png")],
            type: .plan, sessionID: nil)
        ViewSmokeHarness.render(
            PendingMessageCard(queued: withFiles, index: 2,
                               onForceSend: {}, onEdit: {}, onCancel: {}),
            state: state, sizes: [CGSize(width: 600, height: 60)])
    }

    @Test("ModelSwitchCompactionBanner: все фазы")
    func compactionBanner() {
        let state = ViewSmokeHarness.makeState("compaction-banner")
        for phase in [ModelSwitchCompactionNotice.Phase.pending, .running,
                      .compacted, .cancelled, .failed, .rolledBack] {
            ViewSmokeHarness.render(
                ModelSwitchCompactionBanner(
                    notice: notice(phase, error: phase == .failed ? "ошибка сети" : nil),
                    onStop: {}, onRollback: {}, onRetry: {},
                    onChooseModel: { _ in }, onDismiss: {}),
                state: state, sizes: [CGSize(width: 640, height: 260)])
        }
    }

    @Test("SciFi тема: уголки, скан-линии, кнопка")
    func sciFiTheme() {
        let theme = PlanQuestionWizardTheme.dark
        ViewSmokeHarness.renderStandalone(
            ZStack {
                SciFiCornerBrackets(color: theme.accent)
                SciFiScanlines(opacity: 0.2)
                VStack {
                    SciFiPrimaryButton(title: "Готово", enabled: true,
                                       theme: theme, action: {})
                    SciFiPrimaryButton(title: "Недоступно", enabled: false,
                                       theme: theme, action: {})
                }
            },
            sizes: [CGSize(width: 400, height: 200)])
        ViewSmokeHarness.renderStandalone(
            SciFiCornerBrackets(color: PlanQuestionWizardTheme.light.accent),
            sizes: [CGSize(width: 200, height: 120)])
    }

    @Test("InlineEditableField и InlineEditableTextArea")
    func inlineEditors() {
        ViewSmokeHarness.renderStandalone(
            VStack {
                InlineEditableField(title: "Имя", value: "myCoder",
                                    placeholder: "—", onCommit: { _ in })
                InlineEditableField(title: nil, value: "", placeholder: "пусто",
                                    isSecure: true, monospaced: true,
                                    fontSize: 12, fontWeight: .semibold,
                                    editValue: "draft", onCommit: { _ in })
                InlineEditableTextArea(title: "Описание", value: "текст",
                                       placeholder: "—", onCommit: { _ in })
            },
            sizes: [CGSize(width: 420, height: 260)])
    }

    @Test("SettingsCardEmptyState и SettingsSegmentButton")
    func settingsControls() {
        ViewSmokeHarness.renderStandalone(
            VStack {
                SettingsCardEmptyState(icon: "tray", title: "Пусто",
                                       hint: "Добавьте элемент",
                                       actionTitle: "Добавить", action: {})
                SettingsCardEmptyState(icon: "tray", title: "Пусто",
                                       hint: "Без действия",
                                       actionTitle: nil, action: nil)
                SettingsSegmentButton(title: "Вкл", isSelected: true, action: {})
                SettingsSegmentButton(title: "Выкл", isSelected: false, action: {})
            },
            sizes: [CGSize(width: 420, height: 320)])
    }

    @Test("Прочие мелкие компоненты: логотип, мигание, скролл")
    func smallComponents() {
        let state = ViewSmokeHarness.makeState("small-components")
        ViewSmokeHarness.renderStandalone(MiMoLogoMark(size: 32),
                                          sizes: [CGSize(width: 60, height: 60)])
        ViewSmokeHarness.renderStandalone(AttentionBlinkDot(),
                                          sizes: [CGSize(width: 20, height: 20)])
        ViewSmokeHarness.render(ScrollToBottomButton(action: {}), state: state,
                                sizes: [CGSize(width: 60, height: 60)])
    }

    @Test("FlowLayout и MarkdownText с явным цветом")
    func flowLayout() {
        ViewSmokeHarness.renderStandalone(
            FlowLayout(parts: [.text("a"), .bold("b"), .code("c")], fontSize: 12,
                       textColor: Color.mimo.textPrimary),
            sizes: [CGSize(width: 300, height: 120)])
        // macOS 26: без склейки Text + Text текст строки не теряется.
        let line = FlowLayout(parts: [.text("a"), .bold("b"), .code("c")], fontSize: 12).attributedLine
        #expect(String(line.characters) == "ab c ")
        ViewSmokeHarness.renderStandalone(
            MarkdownText(text: "# H\n\nтекст", fontSize: 13,
                         textColor: Color.mimo.textSecondary),
            sizes: [CGSize(width: 400, height: 200)])
        ViewSmokeHarness.renderStandalone(
            MarkdownInline(text: "**a** `b`", fontSize: 11,
                           textColor: Color.mimo.textMuted),
            sizes: [CGSize(width: 300, height: 60)])
    }

    @Test("BottomInputBar: пустой, с текстом, в загрузке")
    func bottomInputBar() {
        let state = ViewSmokeHarness.makeState("bottom-input")
        ViewSmokeHarness.render(
            BottomInputBar(messageText: .constant(""),
                           onSend: {}, onStop: {},
                           attachmentStore: MessageAttachmentStore(),
                           expectedTaskStore: ExpectedTaskStore.shared,
                           showFilePicker: .constant(false),
                           messageQueue: MessageQueue()),
            state: state, sizes: [CGSize(width: 800, height: 120)])
        ViewSmokeHarness.render(
            BottomInputBar(messageText: .constant("запрос"),
                           onSend: {}, onStop: {}, isLoading: true,
                           attachmentStore: MessageAttachmentStore(),
                           expectedTaskStore: ExpectedTaskStore.shared,
                           showFilePicker: .constant(true),
                           messageQueue: MessageQueue(),
                           contextUsage: ContextUsage(usedTokens: 1000, limitTokens: 2000),
                           isCompilingContext: true,
                           contextPreparationStage: "чтение файлов",
                           isLoadingMessages: true),
            state: state, sizes: [CGSize(width: 800, height: 160)])
    }

    @Test("CustomModelEditor и WebProviderLoginView")
    func webProviderEditors() {
        let state = ViewSmokeHarness.makeState("web-editors")
        var config = WebProviderConfig(vendor: .kimi)
        config.manuallyAddedModels = ["manual-model"]
        ViewSmokeHarness.render(
            CustomModelEditor(config: .constant(config), onSave: {}),
            state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(
            WebProviderLoginView(config: config, onConfirmed: {}),
            state: state, sizes: [CGSize(width: 700, height: 500)])
    }

    @Test("AgentResourceLibraryView: скиллы и MCP, с поиском и без")
    func resourceLibrary() {
        let state = ViewSmokeHarness.makeState("resource-library")
        ViewSmokeHarness.render(
            AgentResourceLibraryView(mode: .skills, searchQuery: "",
                                     onInstalled: {}),
            state: state, sizes: [CGSize(width: 700, height: 500)])
        ViewSmokeHarness.render(
            AgentResourceLibraryView(mode: .mcpServers, searchQuery: "git",
                                     onInstalled: {}),
            state: state, sizes: [CGSize(width: 700, height: 500)])
    }

    @Test("ChromecastSection: развёрнута и свёрнута")
    func chromecastSection() {
        let state = ViewSmokeHarness.makeState("chromecast")
        let spoiler = RightPanelSpoilerBinding(collapsed: [], onToggle: { _ in })
        ViewSmokeHarness.render(ChromecastSection(spoiler: spoiler), state: state,
                                sizes: [CGSize(width: 340, height: 300)])
        let collapsed = RightPanelSpoilerBinding(collapsed: [.chromecast],
                                                 onToggle: { _ in })
        ViewSmokeHarness.render(ChromecastSection(spoiler: collapsed), state: state,
                                sizes: [CGSize(width: 340, height: 120)])
    }

    @Test("SpecWizardView: несуществующий проект (ветка initError)")
    func specWizard() {
        let state = ViewSmokeHarness.makeState("spec-wizard")
        ViewSmokeHarness.render(
            SpecWizardView(projectPath: "/tmp/mycoder-missing-\(UUID().uuidString)",
                           projectName: "Missing"),
            state: state, sizes: [CGSize(width: 900, height: 700)])
    }
}
