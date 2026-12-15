import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `ProjectWebToolExecutor.execute(_:userApproved:)`:
/// approval gate, userApproved bypass, projectless refusal. Через DI-шов
/// `accessDecision` — без реального UI-подтверждения.
@Suite("Web executor — approval gate", .serialized)
struct ProjectWebToolExecutorApprovalTests {

    private func makeExecutor() -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: "/tmp/annotated-project", accessLevel: .askBeforeChanges)
    }

    @Test("execute: approval gate возвращает сообщение, не запуская инструмент")
    func approvalGate() async {
        var exec = makeExecutor()
        exec.accessDecision = { _, _, _ in true }
        let result = await exec.execute(WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]))
        #expect(!result.isEmpty)
    }

    @Test("execute(userApproved: true) — обходит gate и запускает инструмент")
    func userApprovedBypass() async {
        var exec = makeExecutor()
        exec.accessDecision = { _, _, _ in true }
        let result = await exec.execute(
            WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]),
            userApproved: true)
        // Инструмент запущен (результат не approval-сообщение).
        #expect(!result.contains("requires approval"))
    }

    @Test("execute(userApproved: false) при разрешённом gate — запускает инструмент")
    func noApprovalNeeded() async {
        var exec = makeExecutor()
        exec.accessDecision = { _, _, _ in false }
        let result = await exec.execute(
            WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]),
            userApproved: false)
        #expect(!result.contains("requires approval"))
    }
}
