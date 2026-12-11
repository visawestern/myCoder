import Foundation
import Testing
@testable import myCoder

/// Покрытие goalRow (проекция цели) и FallbackRouter.findInputElement /
/// composerEmptied (через скриптованный bridge).
@MainActor
@Suite("AppActionRouter.goalRow + FallbackRouter bridge-хелперы")
struct AppActionRouterGoalRowTests {

    // MARK: - goalRow

    @Test("goalRow: полная проекция")
    func goalRowCases() {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let goal = UserGoal(
            id: id,
            title: "Build X",
            plan: [
                UserGoal.PlanItem(title: "Step 1", status: .done),
                UserGoal.PlanItem(title: "Step 2", status: .todo),
            ],
            state: .active,
            createdAt: date,
            updatedAt: date,
            projectPath: "/p",
            chatID: "c1"
        )
        let row = AppActionRouter.shared.goalRow(goal)
        #expect(row["id"] as? String == id.uuidString)
        #expect(row["title"] as? String == "Build X")
        #expect(row["state"] as? String == "active")
        #expect(row["planCount"] as? Int == 2)
        #expect(row["doneCount"] as? Int == 1)
        let plan = row["plan"] as? [[String: Any]]
        #expect(plan?[0]["status"] as? String == "done")
        #expect(plan?[1]["status"] as? String == "todo")
        #expect(row["createdAt"] as? Double == 1_700_000_000)
        #expect(row["updatedAt"] as? Double == 1_700_000_000)
        #expect(row["chatID"] as? String == "c1")
        #expect(row["projectPath"] as? String == "/p")
        // nil-поля → NSNull.
        let row2 = AppActionRouter.shared.goalRow(UserGoal(title: "X"))
        #expect(row2["chatID"] is NSNull)
        #expect(row2["projectPath"] is NSNull)
    }

    // MARK: - FallbackRouter.findInputElement

    @Test("findInputElement: первый существующий селектор")
    func findInputElementFinds() async {
        let bridge = ScriptedJSBridge(results: ["true", "false", "true"])
        #expect(await FallbackRouter.findInputElement(bridge: bridge) == "textarea")
    }

    @Test("findInputElement: ответ-Bool от движка засчитывается (F48)")
    func findInputElementAcceptsBool() async {
        let bridge = ScriptedJSBridge(results: [false, true])
        #expect(await FallbackRouter.findInputElement(bridge: bridge) == "[contenteditable='true']")
    }

    @Test("findInputElement: ничего → textarea по умолчанию")
    func findInputElementFallback() async {
        let bridge = ScriptedJSBridge(results: [])
        #expect(await FallbackRouter.findInputElement(bridge: bridge) == "textarea")
    }

    // MARK: - FallbackRouter.composerEmptied

    @Test("composerEmptied: true, когда текст исчез (нужно подставить мок)")
    func composerEmptiedTrue() async {
        let bridge = ScriptedJSBridge(results: [true])
        #expect(await FallbackRouter.composerEmptied(
            bridge: bridge, inputSelector: "textarea", submittedText: "hi"))
    }

    @Test("composerEmptied: false, когда текст ещё на месте")
    func composerEmptiedFalse() async {
        let bridge = ScriptedJSBridge(results: [false])
        #expect(!(await FallbackRouter.composerEmptied(
            bridge: bridge, inputSelector: "textarea", submittedText: "hi")))
    }

    @Test("composerEmptied: nil от JS → false")
    func composerEmptiedNil() async {
        let bridge = ScriptedJSBridge(results: [nil])
        #expect(!(await FallbackRouter.composerEmptied(
            bridge: bridge, inputSelector: "textarea", submittedText: "hi")))
    }
}

/// Минимальный скриптованный bridge: evaluateJS возвращает значения по очереди.
private final class ScriptedJSBridge: BrowserAutomationBridge {
    let results: [Any?]
    var index = 0
    init(results: [Any?]) { self.results = results }
    func evaluateJS(_ script: String) async throws -> Any? {
        defer { index += 1 }
        return index < results.count ? results[index] : nil
    }
    func navigate(to url: String) async throws {}
    func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
    func click(selector: String) async throws {}
    func readText(selector: String) async throws -> String { "" }
    func exists(selector: String) async throws -> Bool { false }
    func pageText() async throws -> String { "" }
    func currentURL() async throws -> String { "https://example.com" }
    func cookies() async throws -> [BrowserCookie] { [] }
    func setCookies(_ cookies: [BrowserCookie]) async throws {}
    func screenshot(selector: String?) async throws -> Data { Data() }
    func wait(ms: Int) async {}
}
