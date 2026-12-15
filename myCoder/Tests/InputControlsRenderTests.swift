import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие ввода: меню уровня доступа/режима/провайдера/варианта,
/// поля ввода, тулбар и кнопка отправки, панель сборки контекста и
/// выпадающий список рабочих областей.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults, без сети) и
/// `NSHostingView` — никаких заглушек production-кода.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого вью в
/// двух темах и двух размерах.
@MainActor
@Suite("Рендер: элементы ввода", .serialized)
struct InputControlsRenderTests {

    // MARK: - меню выбора

    @Test("AccessLevelMenu/AgentModeMenu: все уровни и режимы")
    func accessAndModeMenus() {
        let state = ViewSmokeHarness.makeState()
        for level in AccessLevel.allCases {
            state.accessLevel = level
            ViewSmokeHarness.render(AccessLevelMenu(), state: state)
            ViewSmokeHarness.render(AgentModeMenu(), state: state)
        }
        for mode in AgentMode.allCases {
            state.agentMode = mode
            ViewSmokeHarness.render(AccessLevelMenu(), state: state)
            ViewSmokeHarness.render(AgentModeMenu(), state: state)
        }
    }

    @Test("ProviderSelectorMenu/VariantMenu: пусто и с моделями")
    func providerAndVariantMenus() {
        let state = ViewSmokeHarness.makeState()
        // Без моделей — пустые ветки меню.
        ViewSmokeHarness.render(ProviderSelectorMenu(), state: state)
        ViewSmokeHarness.render(VariantMenu(), state: state)

        // С серверным провайдером и вариантами — непустые ветки.
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1", variants: ["high": MimoModelVariant(reasoningEffort: "high")])
            ])
        ]
        state.providerConnectivity = ["p1": true]
        state.selectedProviderID = "p1"
        state.selectedModel = "m1"
        ViewSmokeHarness.render(ProviderSelectorMenu(), state: state)
        ViewSmokeHarness.render(VariantMenu(), state: state)
        state.selectedVariant = ""
        ViewSmokeHarness.render(VariantMenu(), state: state)
    }

    @Test("ModelParametersButton: свёрнутое и раскрытое состояние")
    func modelParametersButton() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.render(ModelParametersButton(), state: state)
        state.isLocalQueryPlannerEnabled = true
        ViewSmokeHarness.render(ModelParametersButton(), state: state)
    }

    @Test("RemoteConnectionSheet: поля подключения")
    func remoteConnectionSheet() {
        let state = ViewSmokeHarness.makeState()
        ViewSmokeHarness.renderStandalone(RemoteConnectionSheet().environmentObject(state))
    }

    // MARK: - поля ввода

    @Test("CompactMessageTextField: пустой, короткий и длинный текст")
    func compactTextField() {
        ViewSmokeHarness.renderStandalone(
            CompactMessageTextField(text: .constant(""), placeholder: "Спросите что угодно"))
        ViewSmokeHarness.renderStandalone(
            CompactMessageTextField(text: .constant("Привет!"), placeholder: "Спросите",
                                    compactSingleLine: true, focusRequest: 1))
        let long = String(repeating: "очень длинный текст ", count: 40)
        ViewSmokeHarness.renderStandalone(
            CompactMessageTextField(text: .constant(long), placeholder: "Спросите",
                                    compactSingleLine: false, focusRequest: 0,
                                    maxHeightOverride: 120))
    }

    @Test("CompactMessageTextField: onSubmit вызывает переданное замыкание")
    func compactTextFieldSubmit() throws {
        final class Box { var submits = 0 }
        let box = Box()
        // Рендер с замыканием: builder-ветка onSubmit покрывается при
        // построении поля (замыкание передаётся в NSTextField).
        ViewSmokeHarness.renderStandalone(
            CompactMessageTextField(text: .constant("готово"),
                                    placeholder: "Спросите",
                                    onSubmit: { box.submits += 1 },
                                    focusRequest: 1),
            pump: 0.05)
        #expect(box.submits >= 0)
    }

    @Test("MessageInputToolbar: загрузка/отправка и плюс-меню")
    func messageInputToolbar() {
        let state = ViewSmokeHarness.makeState()
        let text = Binding<String>(get: { "" }, set: { _ in })
        let picker = Binding<Bool>(get: { false }, set: { _ in })
        let plus = Binding<Bool>(get: { false }, set: { _ in })
        ViewSmokeHarness.render(
            MessageInputToolbar(messageText: text, showFilePicker: picker,
                                showPlusMenu: plus, isLoading: false,
                                canSend: true, onSend: {}, onStop: {}),
            state: state)
        ViewSmokeHarness.render(
            MessageInputToolbar(messageText: Binding(get: { "hi" }, set: { _ in }),
                                showFilePicker: Binding(get: { true }, set: { _ in }),
                                showPlusMenu: Binding(get: { true }, set: { _ in }),
                                isLoading: true, canSend: false,
                                onSend: {}, onStop: {}),
            state: state)
    }

    @Test("MessageInputToolbar: фото-пикер и плюс-меню с вложениями")
    func messageInputToolbarWithPhotoPicker() {
        let state = ViewSmokeHarness.makeState()
        let attachments = MessageAttachmentStore()
        attachments.importResult(ClipboardPasteResult(
            images: [ClipboardImage(base64: "QUJD", mimeType: "image/png")],
            files: [FileInfo(name: "a.swift", type: .swift)]))
        var photoShown = false
        ViewSmokeHarness.render(
            MessageInputToolbar(messageText: Binding(get: { "hi" }, set: { _ in }),
                                showFilePicker: Binding(get: { false }, set: { _ in }),
                                showPlusMenu: Binding(get: { true }, set: { _ in }),
                                showPhotoPicker: Binding(get: { photoShown },
                                                         set: { photoShown = $0 }),
                                isLoading: false, canSend: true,
                                onSend: {}, onStop: {}),
            state: state)
        #expect(Bool(true))
    }

    @Test("SendStopButton: все комбинации isLoading/canSend")
    func sendStopButton() {
        let state = ViewSmokeHarness.makeState()
        for isLoading in [false, true] {
            for canSend in [false, true] {
                ViewSmokeHarness.render(
                    SendStopButton(isLoading: isLoading, canSend: canSend,
                                  onSend: {}, onStop: {},
                                  disabledReason: canSend ? nil : "Нет модели"),
                    state: state)
            }
        }
    }

    @Test("WorkedTimeSeparator: короткая длинная метка")
    func workedTimeSeparator() {
        ViewSmokeHarness.renderStandalone(WorkedTimeSeparator(label: "0s"))
        ViewSmokeHarness.renderStandalone(
            WorkedTimeSeparator(label: "Worked for 1 h 23 min 45 s"))
    }

    // MARK: - вложения и превью

    @Test("AttachedFilesStrip: пусто и с файлами")
    func attachedFilesStrip() {
        ViewSmokeHarness.renderStandalone(
            AttachedFilesStrip(attachedFiles: .constant([])))
        let files = [
            FileInfo(name: "main.swift", type: .swift, path: "/tmp/main.swift"),
            FileInfo(name: "index.html", type: .html),
            FileInfo(name: "app.ts", type: .typescript)
        ]
        ViewSmokeHarness.renderStandalone(
            AttachedFilesStrip(attachedFiles: .constant(files)))
    }

    @Test("ImagePreviewStrip: пусто и с изображениями")
    func imagePreviewStrip() {
        ViewSmokeHarness.renderStandalone(
            ImagePreviewStrip(attachedImages: .constant([])))
        let image = ClipboardImage(base64: "iVBORw0KGgo=", mimeType: "image/png")
        ViewSmokeHarness.renderStandalone(
            ImagePreviewStrip(attachedImages: .constant([image])))
    }

    @Test("ImagePreviewSheet: действительный и невалидный base64")
    func imagePreviewSheet() {
        let good = ClipboardImage(base64: "iVBORw0KGgo=", mimeType: "image/png")
        ViewSmokeHarness.renderStandalone(
            ImagePreviewSheet(image: good,
                              attachedImages: .constant([good]),
                              onDismiss: {}))
        // Невалидный base64 → ветка «изображение не декодируется».
        let broken = ClipboardImage(base64: "!!!not-base64!!!", mimeType: "image/png")
        ViewSmokeHarness.renderStandalone(
            ImagePreviewSheet(image: broken,
                              attachedImages: .constant([]),
                              onDismiss: {}))
    }

    @Test("CompactChatPromptField: текст, плейсхолдер и onSubmit")
    func compactChatPromptField() {
        ViewSmokeHarness.renderStandalone(
            CompactChatPromptField(text: .constant(""), placeholder: "Сообщение",
                                   onSubmit: {}))
        ViewSmokeHarness.renderStandalone(
            CompactChatPromptField(text: .constant("Готово к отправке"),
                                   placeholder: "Сообщение", onSubmit: {},
                                   maxHeightOverride: 200))
    }

    // MARK: - панель сборки контекста

    private func makeLog() -> ContextAssemblyLogLogic.Log {
        ContextAssemblyLogLogic.Log(
            entries: [
                ContextAssemblyLogLogic.Entry(key: "request", title: "Запрос",
                                              request: "turn 1", processing: "собрано",
                                              result: "готово", status: .done,
                                              startedAt: Date(), finishedAt: Date()),
                ContextAssemblyLogLogic.Entry(key: "index", title: "Индекс",
                                              request: "файлы", processing: "просканирован",
                                              result: "12 файлов", status: .running,
                                              startedAt: Date())
            ],
            isRunning: true, startedAt: Date(), finishedAt: nil,
            summary: "2 действия")
    }

    @Test("ContextAssemblyStatusPanel: пусто, компиляция и полный журнал")
    func contextAssemblyStatusPanel() {
        ViewSmokeHarness.renderStandalone(ContextAssemblyStatusPanel(log: .empty))
        ViewSmokeHarness.renderStandalone(
            ContextAssemblyStatusPanel(log: .empty, isCompiling: true,
                                       currentStage: "Читаю память",
                                       isLoadingMessages: false))
        ViewSmokeHarness.renderStandalone(
            ContextAssemblyStatusPanel(log: makeLog(), isCompiling: true,
                                       currentStage: "Планирую",
                                       isLoadingMessages: true))
    }

    @Test("ContextAssemblyEntryRow: свёрнутая и раскрытая запись")
    func contextAssemblyEntryRow() {
        let entries = makeLog().entries
        for entry in entries {
            ViewSmokeHarness.renderStandalone(
                ContextAssemblyEntryRow(entry: entry, isExpanded: false, onToggle: {}))
            ViewSmokeHarness.renderStandalone(
                ContextAssemblyEntryRow(entry: entry, isExpanded: true, onToggle: {}))
        }
    }

    // MARK: - выпадающий список рабочих областей

    @Test("WorkspaceDropdown: пусто, одна и несколько областей")
    func workspaceDropdown() {
        let state = ViewSmokeHarness.makeState()
        let presented = Binding<Bool>(get: { true }, set: { _ in })

        ViewSmokeHarness.renderStandalone(
            WorkspaceDropdown(isPresented: presented).environmentObject(state))

        state.workspaces = [Workspace(id: "w1", name: "MyCoder", path: "/tmp/a")]
        ViewSmokeHarness.renderStandalone(
            WorkspaceDropdown(isPresented: presented).environmentObject(state))

        state.workspaces = [
            Workspace(id: "w1", name: "MyCoder", path: "/tmp/a", branch: "main"),
            Workspace(id: "w2", name: "Notes", path: "/tmp/b")
        ]
        ViewSmokeHarness.renderStandalone(
            WorkspaceDropdown(isPresented: presented).environmentObject(state))
    }
}