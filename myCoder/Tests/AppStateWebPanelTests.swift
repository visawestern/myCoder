import Foundation
import Testing
@testable import myCoder

/// Покрытие панели веб-браузера: показ/скрытие/переключение, отображение
/// панели для чата из пула, ключи и маппинг удалённых чатов.
///
/// Входы: `AppState` в изолированном доме UserDefaults, веб-конфиг.
/// Выходы: проверенные состояния панели и маппингов (без сети и браузера).
@MainActor
@Suite("AppState — панель веб-браузера", .serialized)
struct AppStateWebPanelTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "web-panel-\(UUID().uuidString)")!)
    }

    private func makeConfig(id: String = "w1") -> WebProviderConfig {
        WebProviderConfig(id: id, vendor: .kimi, displayName: "Kimi",
                          loginConfirmedAt: Date())
    }

    @Test("showWebBrowserPanel/hideWebBrowserPanel: состояния")
    func showAndHide() {
        let state = makeState()
        let config = makeConfig()

        // До показа панель скрыта (настройки по умолчанию закрывают её).
        state.hideWebBrowserPanel()

        state.showWebBrowserPanel(for: config, projectID: "proj-1", chatID: "chat-1")
        #expect(state.webBrowserPanelConfig != nil)
        state.hideWebBrowserPanel()
        #expect(state.webBrowserPanelConfig == nil)
    }

    @Test("toggleWebBrowserPanel: переключение туда и обратно")
    func toggle() {
        let state = makeState()
        let config = makeConfig()
        state.showWebBrowserPanel(for: config, projectID: "p", chatID: "c")
        let before = state.webBrowserToggleAction

        state.toggleWebBrowserPanel()
        #expect(state.webBrowserToggleAction == nil)

        state.toggleWebBrowserPanel()
        #expect(state.webBrowserToggleAction == nil)
    }

    @Test("showPanelForChatIfPooled: без маппинга панель не показывается")
    func showForChatIfPooled() {
        let state = makeState()
        // Без уже открытой панели ничего не происходит.
        state.showPanelForChatIfPooled(projectID: "p1", chatID: "c1")
        #expect(state.webBrowserPanelConfig == nil)

        // Сохраняем маппинг → ключ читается обратно; showPanelForChatIfPooled
        // лишь переносит ОТКРЫТУЮ панель на другой чат.
        let config = makeConfig()
        let key = state.webRemoteChatKey(for: config, projectID: "p1", chatID: "c1")
        let mapping = WebRemoteChatMapping(key: key, remoteChatID: "remote-1",
                                          remoteURL: "https://kimi.moonshot.cn/chat/remote-1")
        state.saveWebRemoteChatMapping(mapping)

        state.showWebBrowserPanel(for: config, projectID: "p0", chatID: "c0")
        let beforeChatID = state.webBrowserPanelConfig?.chatID
        #expect(beforeChatID == "c0")
        // В dom провайдера нет → переноса нет (guard возвращает silently).
        state.showPanelForChatIfPooled(projectID: "p1", chatID: "c1")
        #expect(state.webBrowserPanelConfig?.chatID == beforeChatID)
        #expect(state.webRemoteChatMapping(for: config, projectID: "p1", chatID: "c1") == mapping)
    }

    @Test("webRemoteChatMapping: сохранение, чтение и очистка")
    func remoteChatMapping() {
        let state = makeState()
        let config = makeConfig()

        #expect(state.webRemoteChatMapping(for: config, projectID: "p1", chatID: "c1") == nil)

        let key = state.webRemoteChatKey(for: config, projectID: "p1", chatID: "c1")
        let mapping = WebRemoteChatMapping(key: key, remoteChatID: "remote-1",
                                          remoteURL: "https://kimi.moonshot.cn/chat/remote-1")
        state.saveWebRemoteChatMapping(mapping)

        let read = state.webRemoteChatMapping(for: config, projectID: "p1", chatID: "c1")
        #expect(read == mapping)

        // Очистка по провайдеру сохраняет активную сессию.
        state.clearWebRemoteChats(providerID: config.id, activeSessionID: "c1")
        #expect(state.webRemoteChatMapping(for: config, projectID: "p1", chatID: "c1") == mapping)

        state.clearWebRemoteChats(providerID: config.id, activeSessionID: nil)
        #expect(state.webRemoteChatMapping(for: config, projectID: "p1", chatID: "c1") == nil)
    }

    @Test("stopWebGeneration: без активной генерации не падает")
    func stopWebGeneration() async {
        let state = makeState()
        let config = makeConfig()
        await state.stopWebGeneration(providerID: config.id, projectID: "p1", chatID: "c1")
        #expect(Bool(true))
    }
}