import Foundation
import Testing
@testable import myCoder

/// Покрытие dispatch-ветвей `AppActionRouter.perform` для `goal.*`:
/// отдельный слой switch-а, который не задевают helper-тесты.
@MainActor
@Suite("AppActionRouter — goal dispatch", .serialized)
struct AppActionRouterGoalDispatchTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "goal-dispatch-\(UUID().uuidString)")!)
    }

    private func cleanGoals() throws {
        let home = AppActionRouter.homeDirectory
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: MyCoderPaths.goalsURL(homeDirectory: home))
    }

    @Test("goal.state/list: пустое хранилище → ответы без падения")
    func stateAndList() async throws {
        try cleanGoals()
        let state = makeState()
        let router = AppActionRouter.shared
        let s = try await router.perform(action: "goal.state", params: [:], appState: state)
        #expect(s["goals"] is [[String: Any]])
        let l = try await router.perform(action: "goal.list", params: [:], appState: state)
        #expect(l["goals"] is [[String: Any]])
    }

    @Test("goal.create/edit/pause/resume/start/delete dispatch-ветви")
    func goalLifecycle() async throws {
        try cleanGoals()
        let state = makeState()
        let router = AppActionRouter.shared

        _ = try await router.perform(action: "goal.create", params: ["title": "Dispatch goal"], appState: state)
        let created = try await router.perform(action: "goal.state", params: [:], appState: state)
        #expect((created["goals"] as? [[String: Any]])?.isEmpty == false)

        _ = try await router.perform(action: "goal.edit", params: ["title": "Renamed"], appState: state)
        _ = try await router.perform(action: "goal.pause", params: [:], appState: state)
        _ = try await router.perform(action: "goal.resume", params: [:], appState: state)
        _ = try await router.perform(action: "goal.start", params: [:], appState: state)
        _ = try await router.perform(action: "goal.delete", params: ["index": 0], appState: state)
        let after = try await router.perform(action: "goal.state", params: [:], appState: state)
        #expect((after["goals"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test("goal.verify: без активной цели — throws notFound")
    func verifyNoGoal() async throws {
        try cleanGoals()
        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "goal.verify", params: ["answer": "да"], appState: state
            )
            Issue.record("expected notFound")
        } catch {
            #expect("\(error)".contains("notFound"), "unexpected: \(error)")
        }
    }
}
