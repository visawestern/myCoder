import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Выбор чата без проекта переключает на «Без проекта» на любом пути
/// (сайдбар, вкладка, REST `session.select`/`session.new`, уведомление).
/// Раньше проект оставался прежним: в шапке висела плашка чужого проекта,
/// а над чатом мог остаться визард этого проекта.
@Suite("Выбор чата без проекта")
@MainActor
struct SessionSelectionWorkspaceTests {
    @Test("selectSession чата без проекта уводит из проекта")
    func standaloneChatLeavesProject() throws {
        let defaults = TestDefaults("session-selection")
        let state = AppState(defaults: defaults)
        let path = NSTemporaryDirectory() + "session-selection-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let project = try #require(state.addWorkspace(path: path))
        let projectChat = state.createProjectSession(in: project, title: "project chat")
        state.selectSession(projectChat)
        #expect(state.selectedWorkspace?.id == project.id)

        let solo = state.createStandaloneSession(title: "solo")
        state.selectSession(solo)

        #expect(state.selectedSession?.id == solo.id)
        #expect(state.selectedWorkspace?.id == ChatSession.standaloneProjectKey)

        // И обратно: чат проекта возвращает его проект.
        state.selectSession(projectChat)
        #expect(state.selectedWorkspace?.id == project.id)
    }
}
