import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Рендер-покрытие ввода, целей, моделей и провайдеров. Вью настоящие;
/// биндинги — константы (рендер не должен менять состояние теста), колбэки —
/// пустые замыкания как тестовые двойники пользовательских действий.
@MainActor
@Suite("View smoke: ввод, цели, модели")
struct InputsGoalsModelsViewSmokeTests {

    private func goal(state: UserGoal.State = .active) -> UserGoal {
        UserGoal(
            title: "Довести покрытие",
            plan: [
                UserGoal.PlanItem(title: "Собрать данные", status: .done),
                UserGoal.PlanItem(title: "Написать тесты", status: .inProgress),
                UserGoal.PlanItem(title: "Прогнать", status: .todo),
            ],
            state: state,
            projectPath: "/tmp/project",
            chatID: "c1"
        )
    }

    private func spoiler() -> RightPanelSpoilerBinding {
        RightPanelSpoilerBinding(collapsed: [], onToggle: { _ in })
    }

    // MARK: - Пустой чат и ввод

    @Test("EmptyChatStateView: пустой, с вложением и очередью")
    func emptyChat() {
        let state = ViewSmokeHarness.makeState("empty-chat")
        ViewSmokeHarness.render(
            EmptyChatStateView(messageText: .constant(""),
                               attachmentStore: MessageAttachmentStore(),
                               showFilePicker: .constant(false),
                               messageQueue: MessageQueue(),
                               expectedTaskStore: ExpectedTaskStore.shared,
                               onSend: {}, onStop: {},
                               isLoading: false, isLoadingChat: false),
            state: state, sizes: [CGSize(width: 800, height: 600)])
        ViewSmokeHarness.render(
            EmptyChatStateView(messageText: .constant("текст запроса"),
                               attachmentStore: MessageAttachmentStore(),
                               showFilePicker: .constant(true),
                               messageQueue: MessageQueue(),
                               expectedTaskStore: ExpectedTaskStore.shared,
                               onSend: {}, onStop: {},
                               isLoading: true, isLoadingChat: true),
            state: state, sizes: [CGSize(width: 800, height: 600)])
    }

    @Test("CenteredInputCard: обычная и загрузка")
    func centeredInput() {
        let state = ViewSmokeHarness.makeState("centered-input")
        ViewSmokeHarness.render(
            CenteredInputCard(messageText: .constant(""), onSend: {}, onStop: {},
                              isLoading: false,
                              attachmentStore: MessageAttachmentStore(),
                              showFilePicker: .constant(false),
                              messageQueue: MessageQueue(),
                              expectedTaskStore: ExpectedTaskStore.shared),
            state: state, sizes: [CGSize(width: 800, height: 300)])
        ViewSmokeHarness.render(
            CenteredInputCard(messageText: .constant("запрос"), onSend: {}, onStop: {},
                              isLoading: true,
                              attachmentStore: MessageAttachmentStore(),
                              showFilePicker: .constant(false),
                              messageQueue: MessageQueue(),
                              expectedTaskStore: ExpectedTaskStore.shared,
                              requestInputFocus: true, autoGrow: true,
                              maxTextHeight: 200),
            state: state, sizes: [CGSize(width: 800, height: 300)])
    }

    @Test("Текстовые поля и панель инструментов ввода")
    func inputFields() {
        let state = ViewSmokeHarness.makeState("input-fields")
        ViewSmokeHarness.render(
            CompactChatPromptField(text: .constant("текст"), placeholder: "Спросите…",
                                   onSubmit: {}, focusRequest: 0,
                                   maxHeightOverride: 120),
            state: state, sizes: [CGSize(width: 600, height: 120)])
        ViewSmokeHarness.render(
            CompactMessageTextField(text: .constant(""), placeholder: "Сообщение",
                                    onSubmit: {}, compactSingleLine: true,
                                    focusRequest: 0, maxHeightOverride: nil),
            state: state, sizes: [CGSize(width: 400, height: 60)])
        ViewSmokeHarness.render(
            MessageInputToolbar(messageText: .constant(""),
                                showFilePicker: .constant(false),
                                showPlusMenu: .constant(true),
                                showPhotoPicker: .constant(false),
                                isLoading: false, canSend: true,
                                onSend: {}, onStop: {}, disabledReason: nil),
            state: state, sizes: [CGSize(width: 500, height: 60)])
        ViewSmokeHarness.render(
            SendStopButton(isLoading: false, canSend: false,
                           onSend: {}, onStop: {}, disabledReason: "нет модели"),
            state: state, sizes: [CGSize(width: 120, height: 40)])
        ViewSmokeHarness.render(SendStopButton(isLoading: true, canSend: true,
                                               onSend: {}, onStop: {},
                                               disabledReason: nil),
                                state: state, sizes: [CGSize(width: 120, height: 40)])
        ViewSmokeHarness.render(WorkedTimeSeparator(label: "12 с"),
                                state: state, sizes: [CGSize(width: 300, height: 30)])
    }

    @Test("PasteAwareMessageTextField: компактный и обычный")
    func pasteAwareField() {
        let state = ViewSmokeHarness.makeState("paste-aware")
        ViewSmokeHarness.render(
            PasteAwareMessageTextField(attachmentStore: MessageAttachmentStore(),
                                       text: .constant(""), placeholder: "Введите",
                                       onSubmit: {}, requestFocus: true,
                                       focusRequest: 0, compact: true),
            state: state, sizes: [CGSize(width: 500, height: 80)])
        ViewSmokeHarness.render(
            PasteAwareMessageTextField(attachmentStore: MessageAttachmentStore(),
                                       text: .constant("многострочный\nтекст"),
                                       placeholder: "", onSubmit: nil,
                                       requestFocus: false, focusRequest: 2,
                                       compact: false),
            state: state, sizes: [CGSize(width: 500, height: 140)])
    }

    @Test("Вложения: полосы, превью и импорт")
    func attachmentViews() {
        let state = ViewSmokeHarness.makeState("attachments")
        let files = [FileInfo(name: "A.swift", type: .swift, path: "/p/A.swift")]
        let image = ClipboardImage(base64: "", mimeType: "image/png")
        ViewSmokeHarness.render(AttachedFilesStrip(attachedFiles: .constant(files)),
                                state: state, sizes: [CGSize(width: 500, height: 80)])
        ViewSmokeHarness.render(AttachedFilesStrip(attachedFiles: .constant([])),
                                state: state, sizes: [CGSize(width: 300, height: 60)])
        ViewSmokeHarness.render(
            ImagePreviewStrip(attachedImages: .constant([image])),
            state: state, sizes: [CGSize(width: 400, height: 120)])
        ViewSmokeHarness.render(
            ImagePreviewSheet(image: image, attachedImages: .constant([image]), onDismiss: {}),
            state: state, sizes: [CGSize(width: 600, height: 400)])
    }

    @Test("Меню плюса и подсказки команд")
    func menus() {
        let state = ViewSmokeHarness.makeState("input-menus")
        ViewSmokeHarness.render(
            PlusMenuView(messageText: .constant("/"),
                         showFilePicker: .constant(false),
                         isPresented: .constant(true),
                         showPhotoPicker: .constant(false), canUseTools: true),
            state: state, sizes: [CGSize(width: 300, height: 400)])
        ViewSmokeHarness.render(
            InputCommandDropdownView(messageText: .constant("/pl"),
                                     contextProvider: {
                InputDropdownDataSource.Context(fileNames: ["A.swift"],
                                                sessionTitles: ["Чат 1"])
            }, onInsert: {}),
            state: state, sizes: [CGSize(width: 400, height: 300)])
    }

    @Test("Панель сборки контекста: с записями и без")
    func contextAssemblyPanel() {
        let state = ViewSmokeHarness.makeState("ctx-assembly")
        let entry = ContextAssemblyLogLogic.Entry(
            key: "files", title: "Файлы проекта",
            request: "прочитать", processing: "фильтр",
            result: "3 файла", status: .done)
        let log = ContextAssemblyLogLogic.Log(
            entries: [entry], isRunning: false, startedAt: Date(),
            finishedAt: Date(), summary: "собрано")
        ViewSmokeHarness.render(
            ContextAssemblyStatusPanel(log: log, isCompiling: false,
                                       currentStage: "", isLoadingMessages: false),
            state: state, sizes: [CGSize(width: 700, height: 300)])
        ViewSmokeHarness.render(
            ContextAssemblyStatusPanel(log: .empty, isCompiling: true,
                                       currentStage: "чтение файлов",
                                       isLoadingMessages: true),
            state: state, sizes: [CGSize(width: 700, height: 200)])
        ViewSmokeHarness.render(
            ContextAssemblyEntryRow(entry: entry, isExpanded: true, onToggle: {}),
            state: state, sizes: [CGSize(width: 600, height: 160)])
    }

    @Test("WorkspaceDropdown и LanguagePickerDropdown")
    func dropdowns() {
        let state = ViewSmokeHarness.makeState("dropdowns")
        state.workspaces = [
            Workspace(name: "Alpha", path: "/tmp/alpha"),
            Workspace(name: "Beta", path: "/tmp/beta", branch: "main"),
        ]
        ViewSmokeHarness.render(WorkspaceDropdown(isPresented: .constant(true)),
                                state: state, sizes: [CGSize(width: 400, height: 300)])
        ViewSmokeHarness.render(LanguagePickerDropdown(selected: .russian, onSelect: { _ in }),
                                state: state, sizes: [CGSize(width: 300, height: 300)])
    }

    @Test("Меню режимов и параметров модели")
    func controlMenus() {
        let state = ViewSmokeHarness.makeState("control-menus")
        ViewSmokeHarness.render(AccessLevelMenu(), state: state,
                                sizes: [CGSize(width: 300, height: 200)])
        ViewSmokeHarness.render(AgentModeMenu(), state: state,
                                sizes: [CGSize(width: 300, height: 200)])
        ViewSmokeHarness.render(ProviderSelectorMenu(), state: state,
                                sizes: [CGSize(width: 300, height: 200)])
        ViewSmokeHarness.render(ModelParametersButton(),
                                state: state, sizes: [CGSize(width: 300, height: 200)])
        ViewSmokeHarness.render(VariantMenu(), state: state,
                                sizes: [CGSize(width: 300, height: 200)])
        ViewSmokeHarness.render(RemoteConnectionSheet(),
                                state: state, sizes: [CGSize(width: 500, height: 400)])
    }

    // MARK: - Цели

    @Test("GoalRow: все состояния цели")
    func goalRowStates() {
        let state = ViewSmokeHarness.makeState("goal-row")
        for goalState in [UserGoal.State.pending, .active, .paused, .error, .done] {
            ViewSmokeHarness.render(
                GoalRow(goal: goal(state: goalState), language: .russian,
                        onAction: { _ in }, onEdit: { _ in }),
                state: state, sizes: [CGSize(width: 700, height: 400)])
        }
    }

    @Test("GoalStatusPanel: с целью и без")
    func goalStatusPanel() {
        let state = ViewSmokeHarness.makeState("goal-panel")
        ViewSmokeHarness.render(
            GoalStatusPanel(context: GoalContext(chatID: "c1")),
            state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(
            GoalStatusPanel(context: GoalContext(projectPath: "/tmp/p")),
            state: state, sizes: [CGSize(width: 600, height: 200)])
    }

    /// Живой дефект 2026-12-06: панель цели отставала на одно
    /// переключение чата (onChange читал старый контекст из захваченного self).
    @Test("GoalStatusPanel: onChange перезагружает с НОВЫМ контекстом")
    func goalStatusPanelReloadsWithNewContext() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/GoalStatusPanel.swift")
        #expect(source.contains("reload(context: newContext)"))
    }

    /// Селект режима контекста переехал в тулбар композера (owner report
    /// 2026-12-06): оверлей на поле не рендерился и был не виден.
    @Test("ContextModePicker живёт в тулбаре, а не оверлеем на поле")
    func contextModePickerInToolbar() throws {
        let toolbar = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        let bar = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/BottomInputBar.swift")
        #expect(toolbar.contains("ContextModePicker()"))
        #expect(!bar.contains("ContextModePicker()"))
    }

    /// Живой дефект 2026-12-06: панель цели не получала последний ответ
    /// модели и показывала «(пусто)» при живом ответе в чате.
    @Test("GoalStatusPanel получает последний ответ модели от композера")
    func goalPanelReceivesLastAssistantText() throws {
        let panel = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/GoalStatusPanel.swift")
        let bar = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/BottomInputBar.swift")
        #expect(panel.contains("lastAssistantText"))
        #expect(bar.contains("lastAssistantText"))
    }

    @Test("GoalVerdictCard: выполнено и не выполнено")
    func goalVerdict() {
        let state = ViewSmokeHarness.makeState("goal-verdict")
        ViewSmokeHarness.render(
            GoalVerdictCard(presentation: .init(complete: true, notDone: [], reason: "всё")),
            state: state, sizes: [CGSize(width: 600, height: 160)])
        ViewSmokeHarness.render(
            GoalVerdictCard(presentation: .init(complete: false,
                                                notDone: ["шаг 1", "шаг 2"],
                                                reason: "не готово")),
            state: state, sizes: [CGSize(width: 600, height: 200)])
    }

    @Test("GoalPromptView и GoalsSection")
    func goalPromptAndSection() {
        let state = ViewSmokeHarness.makeState("goal-prompt")
        ViewSmokeHarness.render(GoalPromptView(text: "Продолжай по плану", language: .russian),
                                state: state, sizes: [CGSize(width: 600, height: 120)])
        ViewSmokeHarness.render(GoalsSection(spoiler: spoiler()),
                                state: state, sizes: [CGSize(width: 320, height: 500)])
        // Свёрнутая секция — вторая ветка спойлера.
        let collapsed = RightPanelSpoilerBinding(collapsed: [.goal], onToggle: { _ in })
        ViewSmokeHarness.render(GoalsSection(spoiler: collapsed),
                                state: state, sizes: [CGSize(width: 320, height: 200)])
    }

    // MARK: - Модели и провайдеры

    @Test("ModelPickerDropdown и ModelRoutingMenu")
    func modelPickers() {
        let state = ViewSmokeHarness.makeState("model-pickers")
        state.customProviders = [
            CustomProvider(id: "c1", name: "Custom", type: .openAI,
                           baseURL: "https://api.example.com/v1", apiKey: "",
                           isEnabled: true, models: ["m1", "m2"], acpEnabled: false),
        ]
        ViewSmokeHarness.render(ModelPickerDropdown(),
                                state: state, sizes: [CGSize(width: 400, height: 400)])
        ViewSmokeHarness.render(ModelRoutingMenu(), state: state,
                                sizes: [CGSize(width: 300, height: 300)])
        ViewSmokeHarness.render(
            ModelMetadataEditor(modelID: "m1", providerID: "c1",
                                serverModel: MimoProviderModel(id: "m1", name: "Model 1")),
            state: state, sizes: [CGSize(width: 500, height: 400)])
    }

    @Test("SpecModelPicker: с группами и пустой")
    func specModelPicker() {
        let state = ViewSmokeHarness.makeState("spec-picker")
        let defaults = UserDefaults(suiteName: "spec-picker-\(UUID().uuidString)")!
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: [],
            customProviders: [CustomProvider(id: "c1", name: "Custom", type: .openAI,
                                             baseURL: "https://api.example.com/v1",
                                             apiKey: "", isEnabled: true,
                                             models: ["m1"], acpEnabled: false)],
            localProviders: [],
            defaults: defaults)
        #expect(!groups.isEmpty)
        ViewSmokeHarness.render(
            SpecModelPicker(title: "Модель", hint: "Выберите",
                            groups: groups,
                            providerID: .constant("c1"), modelID: .constant("m1"),
                            onManageModels: {}),
            state: state, sizes: [CGSize(width: 500, height: 400)])
        ViewSmokeHarness.render(
            SpecModelPicker(title: "Модель", hint: "Нет моделей", groups: [],
                            providerID: .constant(""), modelID: .constant(""),
                            onManageModels: {}),
            state: state, sizes: [CGSize(width: 500, height: 300)])
    }

    @Test("WebProviderCard: подключён и не подключён")
    func webProviderCard() {
        let state = ViewSmokeHarness.makeState("web-card")
        var config = WebProviderConfig(vendor: .kimi)
        config.discoveredModels = [
            WebProviderModel(name: "kimi-k2", isLiveDiscovered: true),
        ]
        config.discoveredEffortLevels = [.low, .high]
        ViewSmokeHarness.render(
            WebProviderCard(config: .constant(config), onSave: {}, onLogin: {},
                            onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { nil }, onRefreshEffort: { nil }),
            state: state, sizes: [CGSize(width: 700, height: 600)])
        var disconnected = WebProviderConfig(vendor: .qwen)
        disconnected.loginConfirmedAt = nil
        ViewSmokeHarness.render(
            WebProviderCard(config: .constant(disconnected), onSave: {}, onLogin: {},
                            onChangeLogin: {}, onRemove: {},
                            onRefreshModels: { "ошибка" }, onRefreshEffort: { nil }),
            state: state, sizes: [CGSize(width: 700, height: 500)])
    }

    @Test("WebProvidersSection и WebModeSelectorView")
    func webSections() {
        let state = ViewSmokeHarness.makeState("web-sections")
        let kimi = WebProviderConfig(vendor: .kimi)
        let qwen = WebProviderConfig(vendor: .qwen)
        _ = qwen
        ViewSmokeHarness.render(WebProvidersSection(),
                                state: state, sizes: [CGSize(width: 800, height: 700)])
        ViewSmokeHarness.render(WebProvidersSection(),
                                state: state, sizes: [CGSize(width: 800, height: 400)])
        var modeConfig = kimi
        modeConfig.discoveredModels = [
            WebProviderModel(name: "kimi-k2", availableEfforts: [.low, .high],
                             isLiveDiscovered: true),
        ]
        modeConfig.discoveredEffortLevels = [.low, .high]
        modeConfig.discoveredFeatureModes = [FeatureMode(name: "deep", icon: "sparkles")]
        ViewSmokeHarness.render(WebModeSelectorView(config: .constant(modeConfig)),
                                state: state, sizes: [CGSize(width: 600, height: 400)])
        ViewSmokeHarness.render(
            ModelPill(model: WebProviderModel(name: "kimi-k2"), isSelected: true,
                      action: {}),
            state: state, sizes: [CGSize(width: 200, height: 40)])
        ViewSmokeHarness.render(
            FeatureModeToggle(mode: FeatureMode(name: "deep", icon: "sparkles"),
                              isSelected: false,
                              action: {}),
            state: state, sizes: [CGSize(width: 200, height: 40)])
    }

    @Test("ProjectAvatarView: с картинкой и без")
    func projectAvatar() {
        let state = ViewSmokeHarness.makeState("avatar")
        let workspace = Workspace(name: "Alpha", path: "/tmp/alpha")
        ViewSmokeHarness.render(
            ProjectAvatarView(workspace: workspace, size: 32,
                              fallbackColor: .blue, fallbackSymbol: "folder"),
            state: state, sizes: [CGSize(width: 60, height: 60)])
    }
}
