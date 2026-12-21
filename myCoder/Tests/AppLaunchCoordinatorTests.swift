import Foundation
import Testing
@testable import MyCoderUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

@MainActor
@Suite("App launch recovery is process-owned")
struct AppLaunchCoordinatorTests {
    @Test("Launch preserves recovery → first hydrate → reconnect across repeated requests")
    func tasksJoinOneLaunch() async {
        let launch = AppLaunchCoordinator()
        var events: [String] = []

        func duplicate() -> Task<Void, Never> {
            launch.startOnce(
                recover: { events.append("duplicate recovery") },
                hydrate: { events.append("duplicate hydration") },
                reconnect: { events.append("duplicate reconnect") }
            )
        }

        let first = launch.startOnce(
            recover: { events.append("recovery") },
            hydrate: {
                events.append("hydrate")
                _ = duplicate()
            },
            reconnect: { events.append("reconnect") }
        )
        let second = duplicate()
        await second.value
        #expect(events == ["recovery", "hydrate", "reconnect"])
        await first.value
        await duplicate().value
        #expect(events == ["recovery", "hydrate", "reconnect"])
    }

    @Test("An observer's cancellation cannot cancel application startup")
    func cancelObserver() async {
        let launch = AppLaunchCoordinator()
        var events: [String] = []
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            let task = launch.startOnce(
                recover: { events.append("recovery") },
                hydrate: {
                    #expect(!Task.isCancelled)
                    events.append("hydrate")
                },
                reconnect: { events.append("reconnect") }
            )
            await task.value
        }.value
        #expect(events == ["recovery", "hydrate", "reconnect"])
    }

    @Test("Hydrating a scene does not pause a goal started after app launch")
    func sceneHydrationKeepsRunningGoal() async throws {
        try #require(TestRunDetector.isRunningTests)
        let state = AppState(defaults: TestDefaults("scene-hydration-goal"),
                             databaseBridge: DatabaseBridge(db: .createInMemory()))
        let home = state.registryHomeDirectory
        try #require(home.deletingLastPathComponent().standardizedFileURL.path
            == FileManager.default.temporaryDirectory.standardizedFileURL.path)
        try #require(home.lastPathComponent.hasPrefix("mycoder-test-home-"))
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record("Could not remove the isolated launch fixture") }
        }
        let goal = UserGoal(id: UUID(), title: "Synthetic live goal", plan: [], state: .active,
                            createdAt: Date(), updatedAt: Date())
        try GoalStore.save([goal], homeDirectory: home)

        await state.initializeDatabase()

        let reloaded = try #require(GoalStore.load(homeDirectory: home).first)
        #expect(reloaded.id == goal.id)
        #expect(reloaded.state == .active)
        #expect(reloaded.lastError == nil)
    }
}
