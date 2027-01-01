import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// User requirement: a chat without a project must not silently write into the
/// home folder. Before the first file change the app asks to create a project
/// in a separate folder; the current turn stops with an honest refusal.
@MainActor
@Suite("Запись из чата без проекта — спросить и создать проект")
struct ProjectlessWriteLogicTests {

    private func tempDir(_ label: String) throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        try #require(path.hasPrefix("/"))
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        try #require(["/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/"]
            .contains { root.path.hasPrefix($0) })
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        try #require(attributes[.type] as? FileAttributeType == .typeDirectory && permissions.intValue & 0o077 == 0)
        let url = root.appendingPathComponent("projectless-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    @Test("Файловые мутации требуют проект, чтение — нет")
    func onlyMutatingToolsRequireProject() {
        #expect(ProjectlessWriteLogic.requiresProject(toolName: "write_file"))
        #expect(ProjectlessWriteLogic.requiresProject(toolName: "edit_file"))
        #expect(!ProjectlessWriteLogic.requiresProject(toolName: "read_file"))
        #expect(!ProjectlessWriteLogic.requiresProject(toolName: "list_dir"))
        #expect(!ProjectlessWriteLogic.requiresProject(toolName: "run_command"))
    }

    @Test("Имя папки проекта выводится из имени файла")
    func suggestsFolderNameFromFile() {
        #expect(ProjectlessWriteLogic.suggestedProjectName(for: "aquarium_3d.html") == "aquarium_3d")
        #expect(ProjectlessWriteLogic.suggestedProjectName(for: "/Users/apple/aquarium_3d.html") == "aquarium_3d")
        #expect(ProjectlessWriteLogic.suggestedProjectName(for: "index.html") == "index")
        #expect(ProjectlessWriteLogic.suggestedProjectName(for: "") == "myCoder-project")
    }

    @Test("Standalone-чат считается чатом без проекта")
    func standaloneSessionIsProjectless() {
        #expect(ProjectlessWorkspaceLogic.isProjectless(sessionDirectory: ChatSession.standaloneProjectKey))
        #expect(ProjectlessWorkspaceLogic.isProjectless(sessionDirectory: nil))
        #expect(ProjectlessWorkspaceLogic.isProjectless(sessionDirectory: "   "))
        #expect(!ProjectlessWorkspaceLogic.isProjectless(sessionDirectory: "/Users/apple/projects/myCoder"))
    }

    @Test("Без ответа пользователя запись не выполняется и возвращается отказ")
    func writeIsRefusedWithoutPrompt() async throws {
        let home = try tempDir("home")
        defer { try? FileManager.default.removeItem(at: home) }
        let executor = ProjectWebToolExecutor(
            projectRoot: home.path,
            accessLevel: .fullAccess,
            isProjectless: true
        )
        let result = await executor.execute(WebToolCall(
            name: "write_file",
            arguments: ["path": "aquarium_3d.html", "content": "<html></html>"]
        ))
        #expect(result.contains("project_required"),
                "фактически: \(result) — ожидался отказ project_required")
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("aquarium_3d.html").path),
                "файл не должен появляться в домашней папке без проекта")
    }

    @Test("После создания проекта текущий ход продолжается в привязанном проекте")
    func createdProjectBindsAndContinues() async throws {
        let home = try tempDir("home")
        let project = try tempDir("project")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: project)
        }
        var prompts = 0
        var successfulWrites: [URL] = []
        var executor = ProjectWebToolExecutor(
            projectRoot: home.path,
            accessLevel: .fullAccess,
            isProjectless: true,
            projectlessWritePrompt: { _ in prompts += 1; return project.path }
        )
        executor.projectlessWriteSelectionCurrent = { $0 == project.path }
        executor.projectlessFirstWriteCompleted = { successfulWrites.append($0) }
        let existing = project.appendingPathComponent("already.html")
        try "original".write(to: existing, atomically: true, encoding: .utf8)
        let refused = await executor.execute(WebToolCall(
            name: "write_file", arguments: ["path": existing.lastPathComponent, "content": "replacement"]
        ), userApproved: true)
        #expect(!refused.hasPrefix("ok:"))
        #expect(try String(contentsOf: existing, encoding: .utf8) == "original")
        #expect(successfulWrites.isEmpty)
        #expect(prompts == 1)

        let result = await executor.execute(WebToolCall(
            name: "write_file",
            arguments: ["path": "aquarium_3d.html", "content": "<html></html>"]
        ))
        #expect(result.hasPrefix("ok: wrote"))
        let target = project.appendingPathComponent("aquarium_3d.html")
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("aquarium_3d.html").path))
        #expect(try String(contentsOf: target, encoding: .utf8) == "<html></html>")
        #expect(successfulWrites.map { $0.resolvingSymlinksInPath().path } == [target.resolvingSymlinksInPath().path])
        #expect(prompts == 2)
        for path in ["../outside", "/tmp/escape", ".env", "master.key", "subdirectory/nested.html"] {
            let denied = await executor.execute(WebToolCall(name: "write_file", arguments: ["path": path, "content": "bad"]))
            #expect(!denied.hasPrefix("ok:"), "\(path): \(denied)")
        }
        let incomplete = await executor.execute(WebToolCall(name: "write_file", arguments: ["path": "incomplete.html"]))
        #expect(!incomplete.hasPrefix("ok:"))
        #expect(prompts == 2)
        let duplicate = await executor.execute(WebToolCall(
            name: "write_file", arguments: ["path": target.lastPathComponent, "content": "replacement"]
        ))
        #expect(!duplicate.hasPrefix("ok:"))
        #expect(try String(contentsOf: target, encoding: .utf8) == "<html></html>")
        #expect(successfulWrites.count == 1)
    }

    @Test("Switching away and back before dispatch expires the first write")
    func stalePickerSelectionDoesNotWrite() async throws {
        let project = try tempDir("stale-selection")
        defer { try? FileManager.default.removeItem(at: project) }
        var presented = false
        let originalVisit = UUID()
        var selectionVisit = originalVisit
        var receipts: [URL] = []
        var executor = ProjectWebToolExecutor(projectRoot: project.path, accessLevel: .fullAccess,
            isProjectless: true, projectlessWritePrompt: { _ in presented = true; return project.path })
        executor.projectlessWriteSelectionCurrent = { _ in selectionVisit == originalVisit }
        executor.projectlessFirstWriteCompleted = { receipts.append($0) }
        let call = WebToolCall(name: "write_file", arguments: ["path": "new.txt", "content": "body"])
        let outcome = await executor.executeAutomatically(call, liveAccessLevel: {
            #expect(presented)
            selectionVisit = UUID()
            return .fullAccess
        })
        #expect(outcome.text.contains("selection expired"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).isEmpty)
        #expect(receipts.isEmpty)
    }

    @Test("В проекте запись работает как раньше")
    func projectWriteStillWorks() async throws {
        let project = try tempDir("project")
        defer { try? FileManager.default.removeItem(at: project) }
        let executor = ProjectWebToolExecutor(
            projectRoot: project.path,
            accessLevel: .fullAccess,
            isProjectless: false
        )
        let result = await executor.execute(WebToolCall(
            name: "write_file",
            arguments: ["path": "aquarium_3d.html", "content": "<html></html>"]
        ))
        #expect(result.hasPrefix("ok: wrote"), "фактически: \(result)")
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("aquarium_3d.html").path))
    }
}
