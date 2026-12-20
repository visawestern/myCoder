import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие row-функций AppActionRouter+Snapshots (чистые проекции).
@MainActor
@Suite("AppActionRouter+Snapshots — row-проекции")
struct AppActionRouterSnapshotRowsTests {

    @Test("providerRows: только включённый STRATA, без архивных провайдеров")
    func providerRowsIncludeEnabledLocalProvider() {
        let state = AppState(defaults: TestDefaults("rows-providers"))
        state.customProviders = [
            CustomProvider(id: "old-custom-ollama", name: "Archived Ollama", type: .ollama,
                           baseURL: "https://archived-ollama.invalid", isEnabled: true),
            CustomProvider(id: "old-custom-opencode", name: "Archived OpenCode", type: .openCodeZen,
                           baseURL: "https://archived-opencode.invalid", isEnabled: true)
        ]
        let localProviders = [
            LocalProviderConfig(id: "l1", kind: .strata, isEnabled: true, models: ["qwen3"]),
            LocalProviderConfig(id: "disabled-strata", kind: .strata, isEnabled: false),
            LocalProviderConfig(id: "old-local-ollama", kind: .ollama, isEnabled: true),
            LocalProviderConfig(id: "old-local-opencode", kind: .openCode, isEnabled: true)
        ]
        let rows = AppActionRouter.shared.providerRows(appState: state, localProviders: localProviders)
        #expect(rows.map { $0["id"] as? String } == ["l1"])
        let local = rows.first { $0["id"] as? String == "l1" }
        #expect(local != nil)
        #expect(local?["isConnected"] as? Bool == true)
        #expect(local?["name"] as? String == "STRATA")
        #expect((local?["models"] as? [String]) == ["qwen3"])
    }

    @Test("workspaceRow: полный словарь, branch nil → NSNull")
    func workspaceRowCases() {
        let w = Workspace(id: "w1", name: "Project", path: "/p", branch: "main")
        let row = AppActionRouter.shared.workspaceRow(w)
        #expect(row["id"] as? String == "w1")
        #expect(row["name"] as? String == "Project")
        #expect(row["path"] as? String == "/p")
        #expect(row["branch"] as? String == "main")
        let noBranch = AppActionRouter.shared.workspaceRow(Workspace(name: "P", path: "/p"))
        #expect(noBranch["branch"] is NSNull)
    }

    @Test("sessionRow: id/title/directory/updatedAt epoch")
    func sessionRowCases() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let s = ChatSession(id: "s1", title: "Chat", updatedAt: date, directory: "/d")
        let row = AppActionRouter.shared.sessionRow(s)
        #expect(row["id"] as? String == "s1")
        #expect(row["title"] as? String == "Chat")
        #expect(row["directory"] as? String == "/d")
        #expect(row["updatedAt"] as? Double == 1_700_000_000)
    }

    @Test("questionRow: id/question/answers/done/summary")
    func questionRowCases() {
        let q = SpecInterviewQuestion(id: "q1", question: "Как?", suggestedAnswers: ["A", "B"], done: true, summary: "sum")
        let row = AppActionRouter.shared.questionRow(q)
        #expect(row["id"] as? String == "q1")
        #expect(row["question"] as? String == "Как?")
        #expect(row["suggestedAnswers"] as? [String] == ["A", "B"])
        #expect(row["done"] as? Bool == true)
        #expect(row["summary"] as? String == "sum")
        let noSummary = AppActionRouter.shared.questionRow(SpecInterviewQuestion(id: "q2", question: "?"))
        #expect(noSummary["summary"] is NSNull)
    }

    @Test("revisionRow: все поля и NSNull для отсутствующих")
    func revisionRowCases() {
        let r = ProjectSpecRevision(
            id: "r1", projectID: "p1", version: 3,
            contentMarkdown: "# Spec", summary: "s", source: "model",
            parentRevisionID: "r0", createdAt: 123)
        let row = AppActionRouter.shared.revisionRow(r)
        #expect(row["id"] as? String == "r1")
        #expect(row["version"] as? Int64 == 3)
        #expect(row["contentMarkdown"] as? String == "# Spec")
        #expect(row["summary"] as? String == "s")
        #expect(row["source"] as? String == "model")
        #expect(row["parentRevisionId"] as? String == "r0")
        #expect(row["createdAt"] as? Int64 == 123)
        let noParent = AppActionRouter.shared.revisionRow(ProjectSpecRevision(
            id: "r2", projectID: "p", version: 1,
            contentMarkdown: "", summary: nil, source: "x",
            parentRevisionID: nil, createdAt: 0))
        #expect(noParent["parentRevisionId"] is NSNull)
        #expect(noParent["summary"] is NSNull)
    }
}
