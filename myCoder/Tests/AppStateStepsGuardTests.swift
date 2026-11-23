import Foundation
import Testing
@testable import myCoder

/// Guard-ветви `AppState+Steps` без вызова `createNewProject`/БД.
@MainActor
@Suite("AppState Steps — guard-ветви")
struct AppStateStepsGuardTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "steps-\(UUID().uuidString)")!)
    }

    @Test("bindSessionToProject: nil sessionID → nil")
    func bindNilSession() {
        let state = makeState()
        #expect(state.bindSessionToProject(sessionID: nil, path: "/tmp/p") == nil)
    }

    @Test("bindSessionToProject: пустой путь → nil")
    func bindEmptyPath() {
        let state = makeState()
        #expect(state.bindSessionToProject(sessionID: "s1", path: "   ") == nil)
    }

    @Test("bindSessionToProject: неизвестная сессия → nil")
    func bindUnknownSession() {
        let state = makeState()
        #expect(state.bindSessionToProject(sessionID: "no-such", path: "/tmp/p") == nil)
    }

    @Test("setSteps/steps: round-trip и nil session")
    func stepsRoundTrip() {
        let state = makeState()
        let step = TaskStep(title: "Do it", status: .waiting)
        state.setSteps([step], for: "s1")
        #expect(state.steps(for: "s1").count == 1)
        #expect(state.steps(for: nil).isEmpty)
    }
}
