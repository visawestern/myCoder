import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Виртуальная папка режима плана (owner 2026-12-08): per-chat in-memory
/// workspace с префиксом `plan://`. Файлы НЕ пишутся на диск, запускать их
/// нельзя; писать/редактировать/читать в plan-режиме можно.
@MainActor
@Suite("Plan workspace — виртуальная папка режима плана")
struct PlanWorkspaceTests {

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-planws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeExecutor(root: URL, session: String) -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: root.path, sessionId: session, accessLevel: .fullAccess)
    }

    @Test("plan:// путь распознаётся, выход за корень отклоняется")
    func virtualPathNormalization() {
        #expect(PlanWorkspacePath.isVirtual("plan://notes/plan.md"))
        #expect(PlanWorkspacePath.relativePath(from: "plan://notes/plan.md") == "notes/plan.md")
        #expect(PlanWorkspacePath.relativePath(from: "plan://") == "")
        #expect(PlanWorkspacePath.relativePath(from: "plan://a/../b.md") == "b.md")
        #expect(PlanWorkspacePath.relativePath(from: "plan://../escape.md") == nil)
        #expect(PlanWorkspacePath.relativePath(from: "plan://a/../../escape.md") == nil)
        #expect(PlanWorkspacePath.relativePath(from: "plan:///etc/passwd") == nil)
        #expect(!PlanWorkspacePath.isVirtual("notes/plan.md"))
        #expect(!PlanWorkspacePath.isVirtual("/plan://x"))
    }

    @Test("write/read виртуальных файлов не трогает диск")
    func writeReadVirtualDoesNotTouchDisk() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-plan-1")
        let w = await exec.execute(WebToolCall(
            name: "write_file",
            arguments: ["path": "plan://draft/detailed.md", "content": "# Detailed\nstep one"]))
        #expect(w.hasPrefix("ok"))
        #expect(w.contains("memory only"), "результат должен честно говорить, что это память, не диск: \(w)")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("draft/detailed.md").path))
        #expect(!FileManager.default.fileExists(atPath: root.path + "/plan:/draft/detailed.md"))
        let r = await exec.execute(WebToolCall(
            name: "read_file", arguments: ["path": "plan://draft/detailed.md"]))
        #expect(r == "# Detailed\nstep one")
    }

    @Test("edit виртуалього файла: уникальная замена и честные отказы")
    func editVirtualSemantics() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-plan-2")
        _ = await exec.execute(WebToolCall(
            name: "write_file",
            arguments: ["path": "plan://a.md", "content": "foo bar foo"]))
        let ambiguous = await exec.execute(WebToolCall(
            name: "edit_file",
            arguments: ["path": "plan://a.md", "old": "foo", "new": "baz"]))
        #expect(ambiguous.contains("matches 2 places"))
        let ok = await exec.execute(WebToolCall(
            name: "edit_file",
            arguments: ["path": "plan://a.md", "old": "foo bar", "new": "baz"]))
        #expect(ok.hasPrefix("ok"))
        let r = await exec.execute(WebToolCall(
            name: "read_file", arguments: ["path": "plan://a.md"]))
        #expect(r == "baz foo")
        let missing = await exec.execute(WebToolCall(
            name: "read_file", arguments: ["path": "plan://nope.md"]))
        #expect(missing.contains("error"))
    }

    @Test("list_dir/grep/glob видят виртуальные файлы")
    func virtualListingSearch() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-plan-3")
        _ = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://notes/one.md", "content": "alpha\nbeta"]))
        _ = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://notes/two.md", "content": "gamma beta"]))
        _ = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://other.md", "content": "beta"]))
        let list = await exec.execute(WebToolCall(
            name: "list_dir", arguments: ["path": "plan://notes"]))
        #expect(list.contains("one.md"))
        #expect(list.contains("two.md"))
        #expect(!list.contains("other.md"))
        let grep = await exec.execute(WebToolCall(
            name: "grep", arguments: ["pattern": "beta", "path": "plan://notes"]))
        #expect(grep.contains("one.md:2"))
        #expect(grep.contains("two.md:1"))
        #expect(!grep.contains("other.md"))
        let glob = await exec.execute(WebToolCall(
            name: "glob", arguments: ["pattern": "notes/*.md", "path": "plan://"]))
        #expect(glob.contains("notes/one.md"))
        #expect(glob.contains("notes/two.md"))
        #expect(!glob.contains("other.md"))
    }

    @Test("виртуальные файлы изолированы по чатам")
    func virtualIsolationPerChat() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = makeExecutor(root: root, session: "chat-iso-a")
        let b = makeExecutor(root: root, session: "chat-iso-b")
        _ = await a.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://secret.md", "content": "a-only"]))
        let fromB = await b.execute(WebToolCall(
            name: "read_file", arguments: ["path": "plan://secret.md"]))
        #expect(fromB.contains("error"), "чужой чат не должен видеть виртуальные файлы: \(fromB)")
    }

    @Test("plan-политика: виртуальные write/edit разрешены только в plan")
    func planPolicyVirtual() {
        let writeVirtual = WebToolCall(name: "write_file",
            arguments: ["path": "plan://x.md", "content": "y"])
        let editVirtual = WebToolCall(name: "edit_file",
            arguments: ["path": "plan://x.md", "old": "a", "new": "b"])
        #expect(PlanModeToolPolicy.decision(for: writeVirtual, mode: .plan) == .execute)
        #expect(PlanModeToolPolicy.decision(for: editVirtual, mode: .plan) == .execute)
        #expect(PlanModeToolPolicy.decision(for: writeVirtual, mode: .compose) == .deny(reason: PlanModeToolPolicy.deniedReason))
        #expect(PlanModeToolPolicy.bypassesApproval(for: writeVirtual, mode: .plan))
        // Обычные пути ФАЙЛОВ ПЛАНА разрешены: хост уводит их в память.
        // Не-плановые пути отклоняются: модель должна остановиться и
        // попросить пользователя переключиться в Coding mode.
        let writePlan = WebToolCall(name: "write_file", arguments: ["path": "docs/detailed-plan.md", "content": "y"])
        #expect(PlanModeToolPolicy.decision(for: writePlan, mode: .plan) == .execute)
        let writeCode = WebToolCall(name: "write_file", arguments: ["path": "src/x.swift", "content": "y"])
        #expect(PlanModeToolPolicy.decision(for: writeCode, mode: .plan)
            == .deny(reason: PlanModeToolPolicy.stopAndAskToSwitchReason))
    }

    @Test("валидация и гейт пропускают plan:// без карточки доступа")
    func validationAndGateVirtual() {
        let call = WebToolCall(name: "write_file",
            arguments: ["path": "plan://x.md", "content": "y"])
        #expect(WebToolProtocolEmulator.validate(call, projectRoot: "/tmp/proj", accessLevel: .askBeforeChanges) == nil)
        #expect(WebToolAccessGate.permission(for: call, accessLevel: .askBeforeChanges, projectRoot: "/tmp/proj") == .allow)
        #expect(WebToolAccessGate.outOfProjectPath(for: call, projectRoot: "/tmp/proj") == nil)
    }

    @Test("shell не может запускать виртуальные файлы")
    func shellCannotExecuteVirtual() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-plan-exec")
        _ = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://run.sh", "content": "echo hi"]))
        let denied = PlanModeToolPolicy.decision(
            for: WebToolCall(name: "run_command", arguments: ["command": "bash plan://run.sh"]),
            mode: .plan)
        guard case .deny = denied else {
            Issue.record("run_command с plan:// должен отклоняться в plan-режиме, получено: \(denied)")
            return
        }
        let result = await exec.execute(WebToolCall(
            name: "run_command", arguments: ["command": "cat plan://run.sh"]))
        #expect(result.contains("error"))
        #expect(result.contains("plan://"))
    }

    @Test("авто-перенаправление: путь файла плана пишется в память, читается обратно")
    func redirectWriteByNormalPath() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var exec = makeExecutor(root: root, session: "chat-redir-1")
        exec.planWorkspaceRedirect = true
        let w = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "docs/detailed-plan.md", "content": "REDIR-OK"]))
        #expect(w.hasPrefix("ok"))
        #expect(w.contains("memory only"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("docs/detailed-plan.md").path))
        let r = await exec.execute(WebToolCall(name: "read_file",
            arguments: ["path": "docs/detailed-plan.md"]))
        #expect(r == "REDIR-OK")
    }

    @Test("запись проектного файла в plan отклоняется и никуда не пишется")
    func redirectRejectsProjectFile() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var exec = makeExecutor(root: root, session: "chat-redir-1b")
        exec.planWorkspaceRedirect = true
        let w = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "Sources/Foo.swift", "content": "code"]))
        #expect(w.contains("STOP"))
        #expect(w.contains("Coding mode"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/Foo.swift").path))
    }

    @Test("авто-перенаправление: edit файла плана правит виртуальную копию, диск цел")
    func redirectEditSeedsFromRealFile() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let realFile = root.appendingPathComponent("docs/detailed-plan.md")
        try FileManager.default.createDirectory(at: realFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "alpha beta".write(to: realFile, atomically: true, encoding: .utf8)
        var exec = makeExecutor(root: root, session: "chat-redir-2")
        exec.planWorkspaceRedirect = true
        let e = await exec.execute(WebToolCall(name: "edit_file",
            arguments: ["path": "docs/detailed-plan.md", "old": "alpha", "new": "gamma"]))
        #expect(e.hasPrefix("ok"))
        let r = await exec.execute(WebToolCall(name: "read_file",
            arguments: ["path": "docs/detailed-plan.md"]))
        #expect(r == "gamma beta")
        let disk = try String(contentsOf: realFile, encoding: .utf8)
        #expect(disk == "alpha beta", "реальный файл проекта в plan-режиме трогать нельзя")
    }

    @Test("авто-перенаправление: запись вне проекта блокируется")
    func redirectBlocksOutsideAbsolute() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var exec = makeExecutor(root: root, session: "chat-redir-3")
        exec.planWorkspaceRedirect = true
        let outside = "/tmp/mimo-redir-outside-\(UUID().uuidString).md"
        let w = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": outside, "content": "x"]))
        #expect(w.contains("STOP"))
        #expect(w.contains("Coding mode"))
        #expect(!FileManager.default.fileExists(atPath: outside))
    }

    @Test("авто-перенаправление: list_dir корня сливает реальные и виртуальные имена")
    func redirectListMergesRoot() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try "real".write(to: root.appendingPathComponent("realfile.md"), atomically: true, encoding: .utf8)
        var exec = makeExecutor(root: root, session: "chat-redir-4")
        exec.planWorkspaceRedirect = true
        _ = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "virt-plan.md", "content": "v"]))
        let list = await exec.execute(WebToolCall(name: "list_dir", arguments: ["path": "."]))
        #expect(list.contains("realfile.md"))
        #expect(list.contains("virt-plan.md"))
    }

    @Test("авто-перенаправление в projectless-чате не спрашивает проект")
    func redirectProjectlessSkipsPrompt() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var exec = ProjectWebToolExecutor(
            projectRoot: root.path, sessionId: "chat-redir-projectless",
            accessLevel: .fullAccess, isProjectless: true)
        exec.planWorkspaceRedirect = true
        // Без фикса executor упёрся бы в projectlessWritePrompt (nil → отказ).
        let w = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "notes/plan.md", "content": "PL-OK"]))
        #expect(w.hasPrefix("ok"))
        #expect(w.contains("memory only"))
        let r = await exec.execute(WebToolCall(name: "read_file",
            arguments: ["path": "notes/plan.md"]))
        #expect(r == "PL-OK")
    }

    @Test("выход за виртуальный корень — честная ошибка, не запись")
    func escapeRejected() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-plan-escape")
        let w = await exec.execute(WebToolCall(name: "write_file",
            arguments: ["path": "plan://../escape.md", "content": "x"]))
        #expect(w.contains("error"))
        let list = await exec.execute(WebToolCall(
            name: "list_dir", arguments: ["path": "plan://"]))
        #expect(!list.contains("escape.md"))
    }
}
