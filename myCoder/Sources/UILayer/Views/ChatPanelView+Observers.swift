import Combine
import SwiftUI

/// Внешние модификаторы `ChatPanelView`: фон, мини-браузер, алерт/шит,
/// наблюдатели состояния и уведомлений. Разбиты на короткие функции с
/// явными типами — одна длинная цепочка в `body` упиралась в лимит
/// проверки типов компилятора (owner 2026-12-12).
extension ChatPanelView {
    /// - Input: колонка панели.
    /// - Output: колонка с фоном, пробником высоты и мини-браузером.
    /// - What: высота панели нужна только для потолка роста поля ввода.
    /// - Dependencies: `browserMinimapOverlay`.
    package func chatPanelChrome<Content: View>(_ content: Content) -> some View {
        let chrome = content
            .background(Color.mimo.background)
            // Высота панели нужна только для потолка роста поля ввода
            // (`ComposerHeightLogic`). Пробник живёт в background и не участвует
            // в layout, поэтому не создаёт цикл «поле выросло → панель измерилась».
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { panelHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, newValue in panelHeight = newValue }
                }
            )
            .overlay(alignment: .bottomTrailing) {
                browserMinimapOverlay
            }
        return idleDiagnosticChrome(chrome)
    }

    /// - Input: нет.
    /// - Output: мини-окно браузера web-провайдера или пусто.
    /// - What: PiP в правом нижнем углу чата; тап раскрывает браузер.
    /// - Dependencies: `WebProviderBrowserPanel`, `BrowserPanelLayoutLogic`.
    package var browserMinimapOverlay: some View {
        // PiP занимает 20% ширины и высоты чата; тап открывает браузер
        // вкладкой на весь чат. Webview пула остаётся живым в обоих режимах.
        GeometryReader { chatArea in
            if !webBrowserPanelExpanded,
               let panelConfig = appState.webBrowserPanelConfig {
                WebProviderBrowserPanel(
                    config: panelConfig,
                    isExpanded: false,
                    onExpand: { webBrowserPanelExpanded = true },
                    onCollapseToMini: { webBrowserPanelExpanded = false },
                    onHide: { appState.hideWebBrowserPanel() },
                    content: { size in
                        SharedCastPanelHost(store: appState.webBrowserCast, config: panelConfig)
                            .frame(width: size.width, height: size.height)
                    },
                    miniSize: BrowserPanelLayoutLogic.miniSize(
                        chatWidth: chatArea.size.width,
                        chatHeight: chatArea.size.height)
                )
                // Окно можно перетащить мышью в любое место чата.
                .movableBrowserMinimap(in: chatArea.size)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, BrowserPanelLayoutLogic.miniTrailingInset)
                .padding(.bottom, BrowserPanelLayoutLogic.miniBottomInset)
                .transition(.scale.combined(with: .opacity))
            }
        }
    }

    /// - Input: панель.
    /// - Output: панель с алертом повторной отправки и шитом капчи.
    /// - What: показ модальных окон панели.
    /// - Dependencies: `retryDialog`, `confirmRetrySend`, `WebCaptchaSolverView`.
    package func chatPresentations<Content: View>(_ content: Content) -> some View {
        let presentedRetry = retryDialog.current
        let resendAlertBinding = Binding<Bool>(
            get: { retryDialog.isPresenting(presentedRetry?.id) },
            set: { newValue in
                if !newValue, let id = presentedRetry?.id { retryDialog.take(matching: id) }
            }
        )
        let limitAlertBinding = Binding<Bool>(
            get: { outputLimitWarningMessage != nil },
            set: { newValue in
                if !newValue { outputLimitWarningMessage = nil }
            }
        )
        let parametersScope = outputLimitModelParametersScope
        let silenceAlertBinding = Binding<Bool>(
            get: { silenceReconnectMessage != nil },
            set: { newValue in
                if !newValue { silenceReconnectMessage = nil }
            }
        )
        return content
            .alert(L.t(AppLocalizationKey.locResendTitle),
                   isPresented: resendAlertBinding, presenting: presentedRetry) { presented in
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {
                    retryDialog.take(matching: presented.id)
                }
                Button(L.t(AppLocalizationKey.locResendConfirm)) {
                    confirmRetrySend(presentedID: presented.id)
                }
            } message: { presented in
                Text(verbatim: presented.prompt)
            }
            .alert(L.t("Provider cuts replies"), isPresented: limitAlertBinding) {
                Button(L.t("Later"), role: .cancel) { outputLimitWarningMessage = nil }
                if let parametersScope {
                    Button(L.t("Open model parameters")) {
                        outputLimitWarningMessage = nil
                        NotificationCenter.default.post(parametersScope.request())
                    }
                }
            } message: {
                Text(outputLimitWarningMessage ?? "")
            }
            .alert(L.t("Connection is silent"), isPresented: silenceAlertBinding) {
                Button(L.t("Keep waiting"), role: .cancel) { silenceReconnectMessage = nil }
                Button(L.t("Reconnect now")) {
                    silenceReconnectMessage = nil
                    streamReconnectSignal.request()
                }
            } message: {
                Text(silenceReconnectMessage ?? "")
            }
            .sheet(item: $captchaSolverContext) { context in
                WebCaptchaSolverView(context: context)
            }
    }

    /// - Input: панель.
    /// - Output: панель с наблюдателями сессии, проекта, темы, модели и загрузки.
    /// - What: первая половина реакций на состояние приложения.
    /// - Dependencies: `AppState`, `messageQueue`.
    package func chatSessionObserversA<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: appState.selectedSessionID) { _, newSessionID in
                handleSelectedSessionChange(newSessionID)
            }
            .onChange(of: appState.selectedWorkspace?.path) { _, _ in
                // M1: switching project changes which project-default routing
                // applies, so reload configuration + journal for the new root.
                reloadModelRouting()
            }
            .onChange(of: appState.appTheme) { _, _ in
                // Rows re-render through the colorScheme environment; refresh the
                // prewarm profile too, otherwise messages loaded after a theme
                // switch would prewarm the old palette.
                prepareMarkdownPrewarmProfile()
            }
            .onChange(of: appState.effectiveSelectedModel()) { _, newModel in
                handleModelSwitch(to: newModel)
            }
            .onChange(of: appState.isLoading) { _, loading in
                if !loading {
                    // Deferred directives are re-assessed at the checkpoint
                    // before the plain queue drains.
                    reevaluateDeferredExpectedTasks()
                    // Stage 4: in orchestrator mode, work the next wave of the
                    // active goal plan (read-only analysis + verification).
                    runOrchestratorGoalWaveIfNeeded()
                    messageQueue.processNext()
                    flushPendingSpecNodePrompt()
                    // Цель стартует только на пустой очереди (директива
                    // 2026-12-05) — не поверх только что завершённого хода.
                    flushPendingGoalLaunch()
                }
            }
    }

    /// - Input: панель.
    /// - Output: панель с наблюдателями стрима, вопросов и загрузки сессии.
    /// - What: вторая половина реакций на состояние приложения и появление.
    /// - Dependencies: `MessageStore`, `AppState`.
    package func chatSessionObserversB<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: appState.environment.workspaceActivity.activeElsewhere(
                outside: appState.environment.turnPhases
            )) { before, after in
                for id in before.subtracting(after) where !appState.environment.isBusyInAnotherWindow(id) {
                    messageStore.reconcileWorkspaceTurn(sessionID: id)
                }
                if let target = pendingGoalLaunch?.chatID, before.contains(target), !after.contains(target) {
                    flushPendingGoalLaunch()
                }
            }
            .onChange(of: appState.pendingQuestionRequest) { _, _ in
                handleOrchestratorQuestion()
            }
            .onChange(of: appState.pendingSpecNodePrompt?.id) { _, _ in
                flushPendingSpecNodePrompt()
            }
            .onChange(of: messageStore.loadedSessionID) { _, sessionID in
                handleLoadedSessionChange(sessionID)
            }
            .onChange(of: messageStore.loadingSessionID) { _, newID in
                appState.loadingChatSessionID = newID
                flushPendingSpecNodePrompt()
            }
            .onAppear {
                handleViewAppear()
            }
            .modifier(ChatPanelPasteRegistration(coordinator: appState.uiServices.paste, store: attachmentStore) { text in
                if messageText.isEmpty {
                    messageText = text
                } else {
                    messageText += text
                }
            })
    }

    /// The panel must still display the same selected session at delivery.
    private var visibleMessageActionScope: ChatMessageActionScope? {
        let sessionID = messageStore.currentSessionID
        guard sessionID == appState.selectedSession?.id,
              !appState.environment.isBusyInAnotherWindow(sessionID) else { return nil }
        return ChatMessageActionScope(windowID: chatExportWindowID, sessionID: sessionID)
    }

    /// - Input: панель.
    /// - Output: панель с подписками на уведомления правки, повтора и остановки.
    /// - What: первая половина подписок `NotificationCenter`.
    /// - Dependencies: `NotificationCenter`.
    package func chatNotificationObserversA<Content: View>(_ content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .editMessage)) { notification in
                guard let id = visibleMessageActionScope?.messageID(in: notification, expecting: .editMessage),
                      admitInlineAction(id) else { return }
                editMessageFromNotification(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .resendMessage)) { notification in
                guard let id = visibleMessageActionScope?.messageID(in: notification, expecting: .resendMessage),
                      admitInlineAction(id) else { return }
                resendMessageFromNotification(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .retryMessage)) { notification in
                guard let messageID = visibleMessageActionScope?.messageID(in: notification, expecting: .retryMessage) else {
                    return
                }
                guard admitInlineAction(messageID) else { return }
                retryAssistantMessage(messageID: messageID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .visibleChatRollbackRequested)) { notification in
                guard let target = visibleMessageActionScope?.visibleRollbackTarget(in: notification),
                      admitInlineAction(target.messageID) else { return }
                Task {
                    await performRollback(targetMessageID: target.messageID, sessionID: target.sessionID)
                }
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .rollbackRequested, object: appState.environment)) { notification in
                handleRollbackRequest(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .stopGeneration)
                .merge(with: NotificationCenter.default.publisher(for: WindowGenerationStopNotification.name))) { notice in
                guard WindowGenerationStopNotification.reaches(notice, owner: appState.environment) else { return }
                stopGeneration()
            }
    }

    /// - Input: панель.
    /// - Output: панель с подписками API, одобрений, экспорта и выбором файлов.
    /// - What: вторая половина подписок `NotificationCenter` и `fileImporter`.
    /// - Dependencies: `NotificationCenter`, `handleImportedFiles`.
    package func chatNotificationObserversB<Content: View>(_ content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(
                for: Notification.Name("openFileInInternalBrowser"))) { notification in
                guard let window = NSApp.keyWindow,
                      appState.workspaceSceneActionAdmission.allowsActiveBackend(for: window, state: appState)
                else { return }
                handleOpenFileInInternalBrowser(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .composerCommand, object: appState.environment)) { note in
                guard let sceneID = passiveScrollSceneID, appState.composerCommandSceneID() == sceneID,
                      let envelope = note.userInfo?["envelope"] as? ComposerCommandEnvelope,
                      let request = envelope.request(for: sceneID,
                                                     currentVisit: appState.workspaceSceneBackendVisit) else { return }
                receiveCommand(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .apiSendRequested, object: appState.environment)) { notification in
                handleAPISendRequest(notification)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .apiCompactionControlRequested, object: appState.environment)) { notification in
                handleAPICompactionControl(notification)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .submitPlanQuestionAnswers, object: appState.environment)) { notification in
                guard let answers = notification.userInfo?["answers"] as? [[String]] else { return }
                submitQuestionAnswers(answers)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .localToolApprovalResolved, object: appState.environment)) { notification in
                handleLocalToolApprovalResolved(notification)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: .webToolApprovalResolved, object: appState.environment)) { notification in
                handleWebToolApprovalResolved(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyEntireChat)) { _ in
                copyEntireChat()
            }
            .onReceive(NotificationCenter.default.publisher(for: .exportChat)) { notification in
                let visibleSession = messageStore.currentSessionID
                guard visibleSession == appState.selectedSession?.id,
                      let scope = ChatExportScope(windowID: chatExportWindowID, sessionID: visibleSession),
                      let variant = scope.variant(for: notification) else { return }
                exportChat(variant: variant, scope: scope)
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                handleImportedFiles(result)
            }
    }
}
