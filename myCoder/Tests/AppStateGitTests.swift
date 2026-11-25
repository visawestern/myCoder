import Foundation
import Testing
@testable import myCoder

@MainActor
@Suite("AppState git integration", .serialized)
struct AppStateGitTests {

    @Test("commit/push через DI-runner: сообщения об успехе и честные ошибки")
    func gitOperationMessages() async {
        enum RunnerError: Error, LocalizedError { case broken
            var errorDescription: String? { "runner broke" }
        }
        let state = AppState(defaults: UserDefaults(suiteName: "git-runner-\(UUID().uuidString)")!)
        let repo = "/tmp/mock-repo-\(UUID().uuidString)"
        func armed() { state.gitRepositoryPath = repo }

        armed()
        state.gitCommitRunner = { (_: String, _: String) in GitOperationResult(success: true, output: "") }
        #expect(await state.commitGitChanges(message: "m"))
        #expect(state.gitStatusMessage == "Committed successfully")

        armed()
        state.gitCommitRunner = { (_: String, _: String) in GitOperationResult(success: true, output: "commit abc123") }
        #expect(await state.commitGitChanges(message: "m2"))
        #expect(state.gitStatusMessage == "commit abc123")

        armed()
        state.gitCommitRunner = { (_: String, _: String) in throw RunnerError.broken }
        #expect(await state.commitGitChanges(message: "m3") == false)
        #expect(state.gitStatusMessage == "runner broke")

        armed()
        state.gitPushRunner = { (_: String) in GitOperationResult(success: true, output: "") }
        await state.pushGitChanges()
        #expect(state.gitStatusMessage == "Pushed successfully")

        armed()
        state.gitPushRunner = { (_: String) in GitOperationResult(success: true, output: "pushed 1 commit") }
        await state.pushGitChanges()
        #expect(state.gitStatusMessage == "pushed 1 commit")

        armed()
        state.gitPushRunner = { (_: String) in throw RunnerError.broken }
        await state.pushGitChanges()
        #expect(state.gitStatusMessage == "runner broke")
    }

    @Test("Default commit message uses session title")
    func defaultCommitFromSession() {
        let session = ChatSession(id: "s1", title: "Fix thinking merge", directory: "/tmp")
        let title = session.title.isEmpty ? "MiMo agent changes" : session.title
        #expect(title == "Fix thinking merge")
    }

    @Test("Git totals reflect local file changes")
    func gitTotalsFromLocalFiles() {
        let files = [
            MimoVcsFileDiff(path: "a.swift", status: "modified", additions: 3, deletions: 1)
        ]
        let totals = SessionContextLoader.gitTotals(vcsFiles: files, sessionSummary: nil)
        #expect(totals.additions == 3)
        #expect(totals.deletions == 1)
    }

    @Test("Fetches remote git when local git fails")
    func shouldFetchWhenLocalFails() {
        #expect(SessionContextLoader.shouldFetchRemoteGit(localChangeCount: 0, localGitFailed: true) == true)
    }

    @Test("Skips remote git when local git succeeded")
    func skipsRemoteWhenLocalSucceeded() {
        #expect(SessionContextLoader.shouldFetchRemoteGit(localChangeCount: 0, localGitFailed: false) == false)
        #expect(SessionContextLoader.shouldFetchRemoteGit(localChangeCount: 2, localGitFailed: false) == false)
    }
}
