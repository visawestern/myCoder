import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("Chat Loading Status Line")
struct ChatLoadingStateTests {

    @Test("Статус-строка загрузки сообщений локализована")
    func loadingMessagesLocalizationExists() {
        let ru = AppLocalization.string(.locLoadingMessages, language: .russian)
        #expect(!ru.isEmpty)
        #expect(ru.contains("Загружаем"))
        let en = AppLocalization.string(.locLoadingMessages, language: .english)
        #expect(!en.isEmpty)
        #expect(en.contains("Loading"))
    }

    @Test("BottomInputBar показывает строку «Загружаем сообщения…»")
    func inputBarRendersLoadingStatusLine() throws {
        let inputBar = try RepoRoot.inputViewsSourceText
        #expect(inputBar.contains("isLoadingMessages"))
        #expect(inputBar.contains("locLoadingMessages"))
        #expect(inputBar.contains("locCompilingPointContext"))
    }

    @Test("Загрузка в пустом чате и inline-индикатор используют ту же формулировку")
    func everyLoadingStateUsesSameWording() throws {
        let panel = try RepoRoot.chatPanelSourceText
        let emptyState = try sourceText("myCoder/Sources/UILayer/Views/Components/EmptyChatStateView.swift")
        #expect(panel.contains("locLoadingMessages"))
        #expect(emptyState.contains("locLoadingMessages"))
        #expect(!panel.contains("locLoadingChat"))
        #expect(!emptyState.contains("locLoadingChat"))
    }

    @Test("API state пробрасывает активную загрузку истории")
    func snapshotExposesLoadingFlag() throws {
        // После разбивки роутера на модули snapshot() живёт в +Snapshots.swift.
        let router = try sourceText("myCoder/Sources/UILayer/Services/AppActionRouter.swift")
        let snapshots = try sourceText("myCoder/Sources/UILayer/Services/AppActionRouter+Snapshots.swift")
        #expect(router.contains("\"isLoadingMessages\"") || snapshots.contains("\"isLoadingMessages\""))
        let generation = try sourceText("myCoder/Sources/UILayer/App/GenerationState.swift")
        #expect(generation.contains("get { generation.loadingChatSessionID }"))
        #expect(generation.contains("set { generation.loadingChatSessionID = newValue }"))
        let panel = try sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Observers.swift")
        #expect(panel.contains(".onChange(of: messageStore.loadingSessionID)"))
        #expect(panel.contains("appState.loadingChatSessionID = newID"))
    }

    @Test("ChatPanelView пробрасывает загрузку истории в строку состояния")
    func panelPassesLoadingFlag() throws {
        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains("isLoadingMessages: messageStore.isLoadingMessages"))
    }

    @Test("Кэш фидов в памяти: повторное открытие не читает базу")
    func cachedFeedIsNotReread() {
        #expect(!SessionReloadLogic.shouldReloadMessages(hasCachedMessages: true))
        #expect(SessionReloadLogic.shouldReloadMessages(hasCachedMessages: false))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
