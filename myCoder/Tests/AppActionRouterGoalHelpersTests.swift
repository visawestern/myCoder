import Foundation
import Testing
@testable import myCoder

/// Покрытие `AppActionRouter+Goals`: goalContext (параметры chatID/projectPath,
/// пустые строки, наследование от выбранной сессии/workspace), goalRow (все
/// поля + NSNull для опциональных), goalState (видимые цели + activeGoalId),
/// applyGoal (create с непустым/пустым заголовком, list, start/resume/pause/
/// delete/edit — все через GoalService в тест-изолированном home),
/// screenshot (путь → captureFailed в headless; без пути → captureFailed),
/// verifyGoal (нет активной цели → notFound).
///
/// Тест-home: `AppActionRouter.homeDirectory` при раннере отдаёт
/// `~/mycoder-test-home` (seam добавлен по аудиту загрязнения) — реальный
/// `~/.mycoder/goals.json` не трогаем.
@MainActor
@Suite("AppActionRouter+Goals — ЦЕЛЬ и скриншоты", .serialized)
struct AppActionRouterGoalHelpersTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "goals-\(UUID().uuidString)")!)
    }

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-goals-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private var home: URL { AppActionRouter.homeDirectory }

    /// Чистит тестовый home между тестами (goals.json переживает прогоны).
    private func cleanHome() throws {
        try? FileManager.default.removeItem(at: MyCoderPaths.goalsURL(homeDirectory: home))
    }

    // MARK: - goalContext

    @Test("goalContext: параметры перебивают контекст; пустые — nil")
    func goalContextOverrides() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        let session = state.createStandaloneSession(title: "Goal chat")
        state.selectedSession = session

        // Без параметров — из выбранной сессии.
        let fromSession = router.goalContext(appState: state)
        #expect(fromSession.chatID == session.id)

        // Параметр перебивает (даже несовпадающий с сессией).
        let withChat = router.goalContext(appState: state,
                                          params: ["chatID": "outside-chat"])
        #expect(withChat.chatID == "outside-chat")

        // Пустая строка/пробелы → nil (не строковое наследование).
        let empty = router.goalContext(appState: state,
                                       params: ["chatID": "   "])
        #expect(empty.chatID == nil)
    }

    @Test("goalContext: projectPath — параметр и пустая строка")
    func goalContextProjectPath() throws {
        let router = AppActionRouter.shared
        let state = makeState()

        let withProject = router.goalContext(appState: state,
                                             params: ["projectPath": "/tmp/ws"])
        #expect(withProject.projectPath == "/tmp/ws")

        let blank = router.goalContext(appState: state,
                                       params: ["projectPath": ""])
        #expect(blank.projectPath == nil)
    }

    // MARK: - goalRow / goalState

    @Test("goalRow: все поля, NSNull для опциональных")
    func goalRowFields() {
        let router = AppActionRouter.shared
        let goal = UserGoal(
            id: UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!,
            title: "Цель",
            plan: [
                UserGoal.PlanItem(title: "шаг 1", status: .done, note: nil),
                UserGoal.PlanItem(title: "шаг 2", status: .todo, note: nil)
            ],
            state: .active,
            createdAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        let row = router.goalRow(goal)
        #expect(row["id"] as? String == "12345678-1234-1234-1234-123456789ABC")
        #expect(row["title"] as? String == "Цель")
        #expect(row["state"] as? String == "active")
        #expect(row["planCount"] as? Int == 2)
        #expect(row["doneCount"] as? Int == 1)
        #expect(row["createdAt"] as? Double == 1_000)
        #expect(row["updatedAt"] as? Double == 2_000)
        #expect(row["chatID"] is NSNull, "непривязанная цель — NSNull")
        #expect(row["projectPath"] is NSNull)
        let plan = row["plan"] as? [[String: Any]]
        #expect(plan?.count == 2)
        #expect(plan?.first?["status"] as? String == "done")
    }

    @Test("goalState: видимые цели + activeGoalId (пустой стор — пустой список)")
    func goalStateShape() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        _ = try tempProjectRoot()

        // Чистый home: пустой список, activeGoalId = NSNull.
        try cleanHome()
        let empty = router.goalState(appState: state)
        #expect((empty["goals"] as? [Any])?.isEmpty == true)
        #expect(empty["activeGoalId"] is NSNull)

        // Сеем активную цель в том же home.
        let goal = UserGoal(title: "Активная", state: .active)
        try GoalStore.upsert(goal, homeDirectory: home)
        let withGoal = router.goalState(appState: state)
        let goals = withGoal["goals"] as? [[String: Any]]
        #expect(goals?.count == 1)
        #expect(withGoal["activeGoalId"] as? String == goal.id.uuidString)
    }

    // MARK: - applyGoal

    @Test("applyGoal: create — reply + созданная цель в списке")
    func applyGoalCreate() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()

        let result = try router.applyGoal(.create(title: "Новая цель"),
                                          appState: state)
        #expect((result["reply"] as? String ?? "").contains("Новая цель"))
        let goals = result["goals"] as? [[String: Any]]
        #expect(goals?.count == 1)
        #expect(goals?.first?["title"] as? String == "Новая цель")
        // План сохранился на диск (round-trip через store).
        #expect(GoalStore.load(homeDirectory: home).count == 1)
    }

    @Test("applyGoal: create с пустым заголовком — «Пустая цель» без записи")
    func applyGoalCreateEmptyTitle() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()

        let result = try router.applyGoal(.create(title: "   "),
                                          appState: state)
        #expect(result["reply"] as? String == "Пустая цель.")
        #expect(GoalStore.load(homeDirectory: home).isEmpty)
    }

    @Test("applyGoal: list — все цели в ответе")
    func applyGoalList() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()
        try GoalStore.upsert(UserGoal(title: "Первая", state: .pending),
                             homeDirectory: home)
        try GoalStore.upsert(UserGoal(title: "Вторая", state: .done),
                             homeDirectory: home)

        let result = try router.applyGoal(.list, appState: state)
        #expect((result["goals"] as? [Any])?.count == 2)
    }

    @Test("applyGoal: start/pause/delete/edit работают без throw")
    func applyGoalStateTransitions() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()
        try GoalStore.upsert(UserGoal(title: "Двигаемая", state: .pending),
                             homeDirectory: home)

        // start: состояние меняется (через GoalService).
        _ = try router.applyGoal(.start, appState: state)
        #expect(GoalStore.load(homeDirectory: home).first?.state == .active)

        // pause → paused.
        _ = try router.applyGoal(.pause, appState: state)
        #expect(GoalStore.load(homeDirectory: home).first?.state == .paused)

        // resume → active.
        _ = try router.applyGoal(.resume, appState: state)
        #expect(GoalStore.load(homeDirectory: home).first?.state == .active)

        // edit: заголовок меняется.
        _ = try router.applyGoal(.edit(title: "Переименованная"), appState: state)
        #expect(GoalStore.load(homeDirectory: home).first?.title == "Переименованная")

        // delete: список пуст.
        _ = try router.applyGoal(.delete(index: nil), appState: state)
        #expect(GoalStore.load(homeDirectory: home).isEmpty)
    }

    @Test("applyGoal: параметры chatID/projectPath из тела влияют на скоуп")
    func applyGoalScopedByParams() throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()

        // Цель создаётся в контексте чужого чата — привязка chatID приехала.
        let result = try router.applyGoal(
            .create(title: "Чат-цель"), appState: state,
            params: ["chatID": "api-chat-1"])
        let goals = result["goals"] as? [[String: Any]]
        #expect(goals?.first?["chatID"] as? String == "api-chat-1")
        #expect(GoalStore.load(homeDirectory: home).first?.chatID == "api-chat-1")
    }

    // MARK: - screenshot

    @Test("screenshot: с path и без — в headless честный captureFailed")
    func screenshotHeadless() throws {
        let router = AppActionRouter.shared
        // Явный путь: guard capture() в headless → броcок failed.
        do {
            _ = try router.screenshot(params: ["path": "/tmp/whatever.png"])
            Issue.record("Expected capture failed in headless")
        } catch let error as AppActionError {
            #expect(error.errorDescription?.contains("no visible window") == true)
        }
        // Без пути: captureAndSave в headless → ScreenshotsStore.Error.
        do {
            _ = try router.screenshot(params: [:])
            Issue.record("Expected ScreenshotsStore error in headless")
        } catch {
            #expect(error is ScreenshotsStore.Error)
        }
    }

    // MARK: - verifyGoal

    @Test("verifyGoal: нет активной цели — notFound(\"active goal\")")
    func verifyGoalNoActive() async throws {
        let router = AppActionRouter.shared
        let state = makeState()
        try cleanHome()

        do {
            _ = try await router.verifyGoal(answer: "ответ", appState: state)
            Issue.record("Expected notFound")
        } catch let error as AppActionError {
            #expect(error.errorDescription == "Active goal not found"
                    || (error.errorDescription ?? "").contains("active goal"))
        }
    }
}