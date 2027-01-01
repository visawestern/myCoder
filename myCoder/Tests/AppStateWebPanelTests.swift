import AppKit
import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие панели веб-браузера: показ/скрытие/переключение, отображение
/// панели для чата из пула, ключи и маппинг удалённых чатов.
///
/// Входы: `AppState` в изолированном доме UserDefaults, веб-конфиг.
/// Выходы: проверенные состояния панели и маппингов (без сети и браузера).
@MainActor
@Suite("AppState — панель веб-браузера", .serialized)
struct AppStateWebPanelTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("web-panel"))
    }

    @Test("A file menu selection preserves its URL and only reuses the current chat's tab")
    func localFilePreviewScope() throws {
        let state = makeState()
        let url = URL(fileURLWithPath: "/tmp/мои файлы/#preview.html")
        state.selectedSession = ChatSession(id: "first", directory: "/tmp/project")
        let original = WebBrowserPanelConfig(providerID: "local-file", providerName: "Local file",
                                              projectID: "/tmp/project", chatID: "first", tabID: UUID())
        state.openWebBrowserPanel(original)
        state.hideWebBrowserPanel()
        let preview = try #require(state.prepareBrowserFile(url))
        #expect(preview.url == url)
        #expect(preview.config == original)
        #expect(state.ownsVisibleBrowserTab(original))
        state.hideWebBrowserPanel()
        state.selectedSession = ChatSession(id: "second", directory: "/tmp/project")
        let other = try #require(state.prepareBrowserFile(url))
        #expect(other.config.chatID == "second")
        #expect(other.config.tabID == nil)
        #expect(state.ownsVisibleBrowserTab(other.config))
        #expect(state.prepareBrowserFile(URL(fileURLWithPath: "/tmp/app.exe")) == nil)
        #expect(state.webBrowserPanelConfig == other.config)
    }

    @Test("openWebBrowserPanel/hideWebBrowserPanel: состояния")
    func showAndHide() {
        let state = makeState()

        // До показа панель скрыта (настройки по умолчанию закрывают её).
        state.hideWebBrowserPanel()

        state.openWebBrowserPanel(WebBrowserPanelConfig(providerID: "internal", providerName: "Browser", projectID: "proj-1", chatID: "chat-1"))
        #expect(state.webBrowserPanelConfig != nil)
        state.hideWebBrowserPanel()
        #expect(state.webBrowserPanelConfig == nil)
    }

    @Test("A generic panel can be hidden without any model-account configuration")
    func toggle() {
        let state = makeState()
        state.openWebBrowserPanel(WebBrowserPanelConfig(providerID: "internal", providerName: "Browser", projectID: "p", chatID: "c"))
        #expect(state.webBrowserToggleAction == .hide)
        state.toggleWebBrowserPanel()
        #expect(state.webBrowserPanelConfig == nil)
    }

    @Test("The current chat can open a browser manually without starting a cast")
    func manualBrowser() {
        let state = makeState()
        state.selectedSession = ChatSession(id: "manual", directory: "/tmp/workspace")
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        #expect(state.webBrowserPanelConfig == nil)
        state.toggleWebBrowserPanel(in: window)
        #expect(state.webBrowserPanelConfig?.chatID == "manual")
        #expect(!state.webBrowserCast.isCasting)
    }

    @Test("The same browser tab reopens without a placeholder")
    func reopenOrdinaryBrowserInSameChat() {
        let state = makeState()
        let config = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "One tab",
                                           projectID: "global", chatID: "provider-default")
        _ = NSApplication.shared
        let originalWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let anotherWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        originalWindow.isReleasedWhenClosed = false
        anotherWindow.isReleasedWhenClosed = false
        defer {
            originalWindow.close()
            anotherWindow.close()
        }
        state.openWebBrowserPanel(config)
        state.toggleWebBrowserPanel(in: originalWindow)
        #expect(state.webBrowserPanelConfig == nil)
        #expect(state.webBrowserToggleAction(in: originalWindow) == .show(config))
        #expect(state.webBrowserToggleAction(in: anotherWindow) == nil)
        #expect(state.webBrowserToggleAction(in: nil) == nil)
        state.toggleWebBrowserPanel(in: anotherWindow)
        #expect(state.webBrowserPanelConfig == nil)
        state.toggleWebBrowserPanel(in: originalWindow)
        #expect(state.webBrowserPanelConfig == config)
        #expect(state.webBrowserCast.config == config)
    }

    @Test("An ordinary local-file cast belongs to its original chat and project")
    func ordinaryFileAndScope() {
        let session = ChatSession(id: "chat", directory: "/tmp/workspace")
        let other = ChatSession(id: "sibling", directory: "/tmp/workspace")
        let cast = WebBrowserPanelConfig(providerID: "local-file", providerName: "Local file",
                                         projectID: "/tmp/workspace", chatID: "chat")
        let archived = WebBrowserPanelConfig(providerID: "old-account", providerName: "Archived",
                                             projectID: "global", chatID: "chat")
        let workspace = Workspace(id: "project", name: "Project", path: "/tmp/workspace")
        #expect(AppState.reusableBrowserCast(cast, workspace: nil, session: session) == cast)
        #expect(AppState.reusableBrowserCast(cast, workspace: nil, session: other) == nil)
        #expect(AppState.reusableBrowserCast(cast, workspace: workspace, session: session) == nil)
        #expect(AppState.reusableBrowserCast(archived, workspace: nil, session: session) == nil)
        #expect(AppState.reusableBrowserCast(nil, workspace: nil, session: session) == nil)
    }

    @Test("Local-file reuse and panel equality reject Unicode-equivalent owner aliases")
    func byteDistinctLocalFileScope() {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        let project = "/tmp/" + composed
        let aliasProject = "/tmp/" + decomposed
        let tab = UUID()
        let config = WebBrowserPanelConfig(providerID: "local-file", providerName: "File",
            projectID: project, chatID: composed, tabID: tab)
        let exact = ChatSession(id: composed, directory: project)
        #expect(AppState.reusableBrowserCast(config, workspace: nil, session: exact) == config)

        let projectAlias = ChatSession(id: composed, directory: aliasProject)
        let chatAlias = ChatSession(id: decomposed, directory: project)
        #expect(AppState.reusableBrowserCast(config, workspace: nil, session: projectAlias) == nil)
        #expect(AppState.reusableBrowserCast(config, workspace: nil, session: chatAlias) == nil)

        for (otherProject, otherChat) in [(aliasProject, composed), (project, decomposed)] {
            let other = WebBrowserPanelConfig(providerID: config.providerID, providerName: config.providerName,
                projectID: otherProject, chatID: otherChat, tabID: tab)
            #expect(other != config)
        }
        let labelChange = WebBrowserPanelConfig(providerID: config.providerID, providerName: "Other",
            projectID: project, chatID: composed, tabID: tab)
        #expect(labelChange != config)
    }

    @Test("Generic panel follows its displayed chat without consulting a model account")
    func showForChatIfPooled() {
        let state = makeState()
        state.showPanelForChatIfPooled(projectID: "p1", chatID: "c1")
        #expect(state.webBrowserPanelConfig == nil)
        state.openWebBrowserPanel(WebBrowserPanelConfig(providerID: "internal", providerName: "Browser", projectID: "p0", chatID: "c0"))
        state.showPanelForChatIfPooled(projectID: "p1", chatID: "c1")
        #expect(state.webBrowserPanelConfig?.providerID == "internal")
        #expect(state.webBrowserPanelConfig?.chatID == "c1")
    }

    @Test("A visible standalone file panel keeps its exact sibling and follows the next chat's directory")
    func retargetStandaloneFilePanel() throws {
        let state = makeState()
        state.selectedWorkspace = nil
        state.selectedSession = ChatSession(id: "first", directory: "/tmp/first-directory")
        let original = WebBrowserPanelConfig(providerID: "local-file", providerName: "Local file",
            projectID: "/tmp/first-directory", chatID: "first", tabID: UUID())
        state.openWebBrowserPanel(original)
        #expect(state.ownsVisibleBrowserTab(original))

        // The lifecycle's ordinary browser fallback is not a local-file namespace.
        state.showPanelForChatIfPooled(projectID: "global", chatID: "first")
        #expect(state.webBrowserPanelConfig == original)
        state.showPanelForChatIfPooled(projectID: "global", chatID: "foreign")
        #expect(state.webBrowserPanelConfig == original)

        state.selectedSession = ChatSession(id: "second", directory: "/tmp/second-directory")
        state.showPanelForChatIfPooled(projectID: "global", chatID: "second")
        let next = try #require(state.webBrowserPanelConfig)
        #expect(next.providerID == "local-file")
        #expect(next.projectID == "/tmp/second-directory")
        #expect(next.chatID == "second" && next.tabID == nil)
        #expect(state.ownsVisibleBrowserTab(next))
        #expect(!state.ownsVisibleBrowserTab(original))
        #expect(state.webBrowserCast.bridge == nil && !state.webBrowserCast.isCasting)
    }

    @Test("Explicit browser tabs are listed in their own chat, remain passive, and respect the cap")
    func registeredTabControls() throws {
        let state = makeState()
        let original = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "Browser",
                                             projectID: "global", chatID: "provider-default")
        state.openWebBrowserPanel(original)
        #expect(state.ownsVisibleBrowserTab(original))
        #expect(state.webBrowserCast.bridge == nil)
        for _ in 0..<8 {
            let current = try #require(state.webBrowserPanelConfig)
            state.addBrowserTab(from: current)
            #expect(state.webBrowserPanelConfig?.tabID != nil)
            #expect(state.webBrowserCast.bridge == nil && !state.webBrowserCast.isCasting)
        }
        let selected = try #require(state.webBrowserPanelConfig)
        #expect(state.webBrowserCast.availableTabs(for: selected).count == 9)
        #expect(!state.webBrowserCast.canAddTab)
        state.addBrowserTab(from: selected)
        #expect(state.webBrowserPanelConfig == selected)

        let foreign = WebBrowserPanelConfig(providerID: selected.providerID, providerName: selected.providerName,
                                            projectID: selected.projectID, chatID: "other", tabID: selected.tabID)
        #expect(state.webBrowserCast.availableTabs(for: foreign).count == 1)
        state.selectBrowserTab(foreign, from: selected)
        #expect(state.webBrowserPanelConfig == selected)
        state.selectBrowserTab(original, from: selected)
        #expect(state.webBrowserPanelConfig == original)
        #expect(state.webBrowserCast.bridge == nil && !state.webBrowserCast.isCasting)
    }
}
