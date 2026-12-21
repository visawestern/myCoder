import Testing
import Foundation
import Combine
import Observation
import Synchronization
@testable import myCoder
import MyCoderTestSupport

/// Книга, п. 3.2: у раскладки окна и связи с провайдерами свои владельцы
/// (`LayoutState`, `ProviderStatusState`). Их изменение не будит подписчиков
/// `AppState` (ленту чата и остальные представления), а представление,
/// прочитавшее поле, получает изменение именно этого поля.
@MainActor
@Suite("Владельцы состояния вместо полей AppState (3.2)")
struct AppStateStoresTests {
    private final class ChangeCounter {
        var count = 0
        var cancellable: AnyCancellable?
    }

    /// Счётчик уведомлений Observation (замыкание onChange — @Sendable).
    private final class Fired: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    private func makeState(_ name: String = "stores") -> AppState {
        AppState(defaults: TestDefaults(name))
    }

    @Test("Смена связи провайдера не будит подписчиков AppState (ленту чата)")
    func connectivityDoesNotWakeAppState() {
        let state = makeState()
        let counter = ChangeCounter()
        counter.cancellable = state.objectWillChange.sink { _ in counter.count += 1 }
        state.providerConnectivity = ["p1": true]
        state.providerConnectivity["p2"] = false
        state.providerModelLoadMessages["p1"] = "Loaded 3 models."
        #expect(counter.count == 0)
        #expect(state.providerConnectivity == ["p1": true, "p2": false])
    }

    @Test("Смена раскладки не будит подписчиков AppState")
    func layoutDoesNotWakeAppState() {
        let state = makeState()
        let counter = ChangeCounter()
        counter.cancellable = state.objectWillChange.sink { _ in counter.count += 1 }
        state.consoleVisible = true
        state.showGoal = true
        state.sidebarVisible = false
        state.showTerminal = true
        #expect(counter.count == 0)
    }

    @Test("Ход, Git, сайдбар, листы, маршрут, вкладки и сервер не будят подписчиков AppState")
    func otherOwnersDoNotWakeAppState() {
        let state = makeState()
        let counter = ChangeCounter()
        counter.cancellable = state.objectWillChange.sink { _ in counter.count += 1 }
        state.isLoading = true
        let turn = state.beginGeneration(sessionID: "s1", assistantID: "owner-fixture")
        #expect(state.isStreaming && state.streamingSessionIDs == ["s1"])
        state.gitBranch = "feature"
        state.workspaceFilterQuery = "app"
        state.showSettings = true
        state.modelRoutingRevision += 1
        state.openChatTabs = []
        state.serverConnected = true
        #expect(counter.count == 0)
        #expect(state.isLoading && state.gitBranch == "feature" && state.serverConnected)
        let ended = state.endGeneration(turn)
        #expect(ended)
        #expect(!state.isStreaming && state.streamingSessionIDs.isEmpty)
        #expect(counter.count == 0)
    }

    @Test("A pending question only updates its own readers, not the whole AppState")
    func pendingQuestionDoesNotWakeWholeWindow() {
        let state = makeState("pending-question")
        let broad = ChangeCounter()
        broad.cancellable = state.objectWillChange.sink { _ in broad.count += 1 }
        let reader = Fired()
        withObservationTracking {
            _ = state.pendingQuestionRequest
        } onChange: {
            reader.count.withLock { $0 += 1 }
        }

        let request = PendingQuestionRequest(requestID: "question", sessionID: "chat", questions: [])
        state.pendingQuestionRequest = request
        #expect(state.generation.pendingQuestionRequest == request)
        #expect(reader.value == 1)
        #expect(broad.count == 0)
        state.pendingQuestionRequest = nil
        #expect(state.generation.pendingQuestionRequest == nil)
        #expect(broad.count == 0)
    }

    @Test("Сохранённые настройки наблюдает их владелец, а не всё окно")
    func settingsNotifyOnlyTheirReadersAndPersist() {
        let defaults = TestDefaults("settings-owner")
        defaults.set(Data(#"{"codeFontSize":17,"wrapLongLines":false}"#.utf8), forKey: "com.mycoder.settings")
        let state = AppState(defaults: defaults)
        let window = ChangeCounter()
        window.cancellable = state.objectWillChange.sink { _ in window.count += 1 }
        let settings = Fired()
        let previous = withObservationTracking {
            state.settings.codeFontSize
        } onChange: {
            settings.count.withLock { $0 += 1 }
        }
        #expect(previous == 17)
        state.updateSettings { $0.codeFontSize = 19 }
        #expect(window.count == 0)
        #expect(settings.value == 1)

        let reopened = AppState(defaults: defaults)
        #expect(reopened.settings.codeFontSize == 19)
        #expect(!reopened.settings.wrapLongLines)
    }

    @Test("Остальные поля AppState по-прежнему публикуют изменения")
    func publishedFieldsStillPublish() {
        let state = makeState()
        let counter = ChangeCounter()
        counter.cancellable = state.objectWillChange.sink { _ in counter.count += 1 }
        state.selectedModel = "m1"
        #expect(counter.count > 0)
    }

    @Test("Выбор того же чата не обновляет всё окно")
    func selectingSameChatIsSilent() throws {
        let db = DatabaseManager.createInMemory()
        let state = AppState(defaults: TestDefaults("same-selection-owner"), databaseBridge: DatabaseBridge(db: db))
        let current = ChatSession(id: "a", title: "Current title")
        let stale = ChatSession(id: current.id, title: "Stale title")
        let other = ChatSession(id: "b")
        let projectPath = "/fixtures/project"
        try db.insertProject(id: projectPath, name: "Fixture", path: projectPath)
        try db.insertSession(id: current.id, projectId: projectPath, title: current.title, directory: projectPath)
        state.sessions = [current, other]
        state.selectedSession = current

        let counter = ChangeCounter()
        counter.cancellable = state.objectWillChange.sink { _ in counter.count += 1 }
        state.selectedSession = stale
        #expect(state.selectedSession?.title == current.title)
        #expect(counter.count == 0)

        state.setCurrentSessionGoal("Persisted goal")
        #expect(state.currentSessionGoal == "Persisted goal")
        #expect(state.sessions.first?.sessionGoal == "Persisted goal")
        #expect(try db.getSessionGoal(sessionId: current.id) == "Persisted goal")
        #expect(counter.count > 0)

        let afterGoal = counter.count
        state.selectedSession = stale
        #expect(counter.count == afterGoal)
        #expect(state.currentSessionGoal == "Persisted goal")

        state.selectedSession = other
        #expect(state.selectedSession?.id == other.id)
        #expect(counter.count > afterGoal)

        state.selectedSession = nil
        #expect(state.selectedSession == nil)
        let afterDeselect = counter.count
        state.selectedSession = nil
        #expect(counter.count == afterDeselect)
    }

    @Test("Представление, прочитавшее связь, получает её изменение, а раскладка его не трогает")
    func readerOfConnectivityIsNotifiedOnlyForIt() {
        let state = makeState()
        let fired = Fired()
        withObservationTracking {
            _ = state.providerConnectivity["p1"]
        } onChange: {
            fired.count.withLock { $0 += 1 }
        }
        state.showGoal = true
        #expect(fired.value == 0)
        state.providerConnectivity = ["p1": true]
        #expect(fired.value == 1)
    }


    @Test("A fresh settings owner reads the legacy sidebar keys instead of a previous window's snapshot")
    func legacySidebarDefaultsAreReopenedIndependently() throws {
        try #require(TestRunDetector.isRunningTests)
        try withTestDefaults("legacy-sidebar-relaunch") { seed in
            let bridge = DatabaseBridge(db: .createInMemory())
            let pinsKey = "com.mycoder.pinnedSidebarItems"
            let expandedKey = "com.mycoder.expandedSidebarChatIDs"
            let settingsKey = "com.mycoder.settings"
            seed.set(["project:old", "chat:shared"], forKey: pinsKey)
            seed.set(["chat:shared"], forKey: expandedKey)
            seed.set(Data(#"{"codeFontSize":17,"wrapLongLines":false}"#.utf8), forKey: settingsKey)
            let previous = AppState(defaults: seed, databaseBridge: bridge)
            #expect(previous.pinnedSidebarItemIDs == ["project:old", "chat:shared"])
            #expect(previous.expandedSidebarChatIDs == ["chat:shared"])
            #expect(previous.settings.codeFontSize == 17 && !previous.settings.wrapLongLines)

            let saved = try #require(UserDefaults(suiteName: seed.suiteName))
            saved.set(["project:new"], forKey: pinsKey)
            saved.set(["chat:new"], forKey: expandedKey)
            saved.set(Data(#"{"codeFontSize":23,"wrapLongLines":true}"#.utf8), forKey: settingsKey)
            let reopened = AppState(defaults: saved, databaseBridge: bridge)
            #expect(reopened.pinnedSidebarItemIDs == ["project:new"])
            #expect(reopened.expandedSidebarChatIDs == ["chat:new"])
            #expect(reopened.settings.codeFontSize == 23 && reopened.settings.wrapLongLines)

            reopened.toggleSidebarPin(id: "chat:added")
            reopened.toggleSidebarChatExpansion("chat:new")
            #expect(saved.stringArray(forKey: pinsKey) == ["chat:added", "project:new"])
            #expect(saved.stringArray(forKey: expandedKey) == [])
            let thirdDefaults = try #require(UserDefaults(suiteName: seed.suiteName))
            let third = AppState(defaults: thirdDefaults, databaseBridge: bridge)
            #expect(third.pinnedSidebarItemIDs == ["chat:added", "project:new"])
            #expect(third.expandedSidebarChatIDs.isEmpty)
            #expect(previous.pinnedSidebarItemIDs == ["project:old", "chat:shared"])
            #expect(previous.expandedSidebarChatIDs == ["chat:shared"])
            #expect(previous.settings.codeFontSize == 17 && !previous.settings.wrapLongLines)
        }
    }

    @Test("Раскладка восстанавливается из настроек после перезапуска")
    func layoutIsRestoredAfterRelaunch() {
        let defaults = TestDefaults("stores-relaunch")
        let first = AppState(defaults: defaults)
        first.showGoal = true
        first.consolePlacement = .bottomPanel
        let second = AppState(defaults: defaults)
        #expect(second.showGoal)
        #expect(second.consolePlacement == .bottomPanel)
    }
}
