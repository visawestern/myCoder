import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// C2/T7 (ревью 2026-12-13): ход из очереди или фоновый ход исполнял команды
/// и правки в папке ВИДИМОГО чата и видел его цель.
@Suite("Папка инструментов и цель — чата хода")
struct TurnToolRootTests {
    @Test("Чат без проекта работает в домашней папке, чат проекта — в своей")
    func workingDirectoryFollowsSession() {
        #expect(ProjectlessWorkspaceLogic.workingDirectory(
            sessionDirectory: "/p/a", workspacePath: nil, homeDirectory: "/h") == "/p/a")
        #expect(ProjectlessWorkspaceLogic.workingDirectory(
            sessionDirectory: ChatSession.standaloneProjectKey, workspacePath: "/p/b",
            homeDirectory: "/h") == "/h")
    }

    @Test("Отправка не читает папку и цель видимого чата")
    func sendPathUsesTurnSession() throws {
        let files = [
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectSendPreparation.swift",
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectSend.swift",
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectOpenAI.swift",
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectSendContext.swift",
        ]
        for file in files {
            let source = try RepoRoot.sourceText(file)
            #expect(!source.contains("appState.toolWorkingDirectory\n"), "\(file)")
            #expect(!source.contains("= appState.toolWorkingDirectory"), "\(file)")
            #expect(!source.contains("projectRoot: appState.toolWorkingDirectory"), "\(file)")
            #expect(!source.contains("appState.currentSessionGoal"), "\(file)")
            #expect(!source.contains("appState.selectedSession?.sessionGoal"), "\(file)")
        }
    }
}
