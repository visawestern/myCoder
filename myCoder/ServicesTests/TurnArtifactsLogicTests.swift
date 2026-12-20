import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Результаты хода: файлы из чата (книга, п. 7.4)")
struct TurnArtifactsLogicTests {

    private func toolCall(_ name: String, _ args: String) -> MessagePartContent {
        .toolCall(name: name, args: args, result: "ok", callID: UUID().uuidString)
    }

    @Test("Созданные и изменённые файлы собираются без дублей")
    func collectsFilesWithoutDuplicates() {
        let parts: [MessagePartContent] = [
            .text("пишу"),
            toolCall("write_file", #"{"path":"aquarium.html","content":"…"}"#),
            toolCall("edit_file", #"{"path":"aquarium.html","old":"a","new":"b"}"#),
            toolCall("append_file", #"{"path":"notes/readme.md","content":"…"}"#),
        ]
        let artifacts = TurnArtifactsLogic.artifacts(from: parts)
        #expect(artifacts.map(\.path) == ["aquarium.html", "notes/readme.md"])
        #expect(artifacts.first?.tool == "write_file")
    }

    @Test("Виртуальные plan-файлы и чужие инструменты не попадают")
    func skipsVirtualAndNonFileTools() {
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"plan://plan.md","content":"…"}"#),
            toolCall("read_file", #"{"path":"a.swift"}"#),
            toolCall("write_file", #"{"path":"   "}"#),
            toolCall("write_file", "не json"),
        ]
        #expect(TurnArtifactsLogic.artifacts(from: parts).isEmpty)
    }

    @Test("Старые записи key=value продолжают разрешать простые пути")
    func parsesKeyValueArguments() {
        #expect(TurnArtifactsLogic.arguments("path=aquarium.html content=<html>")
                == ["path": "aquarium.html", "content": "<html>"])
        let parts: [MessagePartContent] = [
            .toolCall(name: "write_file", args: "path=index.html content=x", result: "ok", callID: "1")
        ]
        #expect(TurnArtifactsLogic.artifacts(from: parts).map(\.path) == ["index.html"])
    }

    @Test("Проваленные и незавершённые вызовы не считаются результатом хода")
    func skipsFailedAndRunningCalls() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "write_file", args: #"{"path":"failed.html"}"#,
                      result: "error: cannot write", callID: "1"),
            .toolCall(name: "write_file", args: #"{"path":"running.html"}"#,
                      result: nil, callID: "2"),
            .toolCall(name: "write_file", args: #"{"path":"done.html"}"#,
                      result: "ok: wrote 10 chars", callID: "3"),
        ]
        #expect(TurnArtifactsLogic.artifacts(from: parts).map(\.path) == ["done.html"])
    }

    @Test("Direct file writes retain only the exact path, including whitespace and Unicode",
          arguments: ["write_file", "append_file", "edit_file"])
    func recordsExactDirectArtifactPath(_ tool: String) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "отчёт декабрь.html "
        let written = root.appendingPathComponent(path)
        try "correct".write(to: written, atomically: true, encoding: .utf8)
        try "unrelated".write(to: root.appendingPathComponent("отчёт"), atomically: true, encoding: .utf8)

        let args = TurnArtifactsLogic.timelineArguments(
            tool: tool, arguments: ["path": path, "content": "body", "old": "before", "new": "after"],
            projectRoot: root.path)
        #expect(TurnArtifactsLogic.arguments(args) == ["path": path])
        let artifact = try #require(TurnArtifactsLogic.artifacts(from: [toolCall(tool, args)]).first)
        #expect(artifact.path == path)
        let url = TurnArtifactsLogic.url(for: artifact.path, projectRoot: root.path)
        #expect(try String(contentsOf: url, encoding: .utf8) == "correct")
        #expect(TurnArtifactsLogic.artifacts(from: [
            .toolCall(name: tool, args: args, result: "error: cannot write", callID: "failed"),
            .toolCall(name: tool, args: args, result: nil, callID: "running"),
        ]).isEmpty)
    }

    @Test("New Direct file metadata does not link to a project root, sibling, or symlink escape")
    func rejectsNonProjectArtifactMetadata() throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-scope-\(UUID().uuidString)", isDirectory: true)
        let root = fixture.appendingPathComponent("project", isDirectory: true)
        let sibling = fixture.appendingPathComponent("project-copy", isDirectory: true)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: fixture) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: sibling)
        for path in [".", root.path, "../project-copy/result.txt", "escape/result.txt",
                     sibling.appendingPathComponent("result.txt").path] {
            let args = TurnArtifactsLogic.timelineArguments(
                tool: "write_file", arguments: ["path": path], projectRoot: root.path)
            #expect(TurnArtifactsLogic.artifacts(from: [toolCall("write_file", args)]).isEmpty)
        }
        for unboundRoot in ["", "relative", "/"] {
            let args = TurnArtifactsLogic.timelineArguments(
                tool: "write_file", arguments: ["path": "result.txt"], projectRoot: unboundRoot)
            #expect(TurnArtifactsLogic.artifacts(from: [toolCall("write_file", args)]).isEmpty)
        }
        let virtual = TurnArtifactsLogic.timelineArguments(
            tool: "write_file", arguments: ["path": "plan://abstract plan.md", "content": "body"], projectRoot: root.path)
        #expect(TurnArtifactsLogic.arguments(virtual) == ["path": "plan://abstract plan.md"])
        #expect(TurnArtifactsLogic.artifacts(from: [toolCall("write_file", virtual)]).isEmpty)
        #expect(TurnArtifactsLogic.timelineArguments(
            tool: "read_file", arguments: ["path": "simple.txt"], projectRoot: root.path) == "path=simple.txt")
    }

    @Test("Virtual Plan mutations do not publish the unchanged disk file",
          arguments: ["write_file", "append_file", "edit_file"], [true, false])
    func recordsOnlyRealDiskArtifacts(_ name: String, planRedirect: Bool) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("plan-artifacts-\(UUID())", isDirectory: true)
        let path = "plans/вёрстка.HTML"
        let file = root.appendingPathComponent(path)
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try "disk seed".write(to: file, atomically: true, encoding: .utf8)
        let arguments = [
            "write_file": ["path": path, "content": "new"],
            "append_file": ["path": path, "content": "new"],
            "edit_file": ["path": path, "old": "disk", "new": "virtual"]
        ]
        let args = try #require(arguments[name])
        var executor = ProjectWebToolExecutor(projectRoot: root.path, sessionId: "fixture",
                                              accessLevel: .fullAccess, homeDirectory: root)
        executor.planWorkspaceRedirect = planRedirect
        let expectedText = try #require(["write_file": "new", "append_file": "disk seednew",
                                         "edit_file": "virtual seed"][name])
        let result = await executor.execute(WebToolCall(name: name, arguments: args))
        let metadata = TurnArtifactsLogic.timelineArguments(
            tool: name, arguments: args, projectRoot: root.path, planWorkspaceRedirect: executor.planWorkspaceRedirect)
        let parts: [MessagePartContent] = [.toolCall(name: name, args: metadata, result: result, callID: "fixture")]
        if planRedirect {
            let expectedResult = name == "edit_file"
                ? "ok: edited \(path) (memory only — virtual plan workspace, not on disk)"
                : "ok: wrote \(path) (\(expectedText.count) chars, memory only — virtual plan workspace, not on disk)"
            #expect(result == expectedResult)
            #expect(try String(contentsOf: file, encoding: .utf8) == "disk seed")
            #expect(try await executor.services.planWorkspaces.read(sessionID: "fixture", relativePath: path) == expectedText)
            #expect(TurnArtifactsLogic.arguments(metadata) == ["path": "plan://" + path])
            #expect(TurnArtifactsLogic.artifacts(from: parts).isEmpty)
        } else {
            let expectedResult = name == "edit_file" ? "ok: edited \(path)" : "ok: wrote \(expectedText.count) chars to \(path)"
            #expect(result == expectedResult)
            #expect(try String(contentsOf: file, encoding: .utf8) == expectedText)
            #expect(TurnArtifactsLogic.arguments(metadata) == ["path": path])
            #expect(TurnArtifactsLogic.artifacts(from: parts).map(\.path) == [path])
        }
    }

    @Test("Absolute Plan redirect uses the same virtual path as the writer")
    func mapsAbsoluteRedirectAndKeepsExplicitVirtualName() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("plan-presentation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = ProjectWebToolExecutor(projectRoot: root.path, homeDirectory: root)
        let absolute = root.appendingPathComponent("docs/plan.md").path
        let relative = try #require(executor.redirectRelativePath(for: absolute))
        let virtual = "plan://" + relative
        for path in [absolute, virtual] {
            let metadata = TurnArtifactsLogic.timelineArguments(
                tool: "write_file", arguments: ["path": path], projectRoot: root.path, planWorkspaceRedirect: true)
            #expect(TurnArtifactsLogic.arguments(metadata) == ["path": virtual])
        }
        let rootMetadata = TurnArtifactsLogic.timelineArguments(
            tool: "append_file", arguments: ["path": root.path], projectRoot: root.path, planWorkspaceRedirect: true)
        #expect(TurnArtifactsLogic.arguments(rootMetadata).isEmpty)
    }

    @Test("Путь разрешается от корня проекта, существование проверяется")
    func resolvesAndChecksExistence() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("out.html")
        try "<html></html>".write(to: file, atomically: true, encoding: .utf8)

        #expect(TurnArtifactsLogic.exists(path: "out.html", projectRoot: root.path))
        #expect(!TurnArtifactsLogic.exists(path: "missing.html", projectRoot: root.path))
        #expect(TurnArtifactsLogic.url(for: "out.html", projectRoot: root.path).path == file.path)
        #expect(TurnArtifactsLogic.url(for: "/abs/x.swift", projectRoot: root.path).path == "/abs/x.swift")
    }

    @Test("Artifact actions require a regular file, not a replacement folder")
    func rejectsDirectoryReusingArtifactFilename() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("artifact-file-kind-\(UUID())", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let file = root.appendingPathComponent("report.html")
        let alias = root.appendingPathComponent("report-link.html")
        try "sample HTML".write(to: file, atomically: true, encoding: .utf8)
        try fileManager.createSymbolicLink(at: alias, withDestinationURL: file)
        let isAvailable: (URL) -> Bool = { url in
            TurnArtifactsLogic.exists(path: url.lastPathComponent, projectRoot: root.path, fileManager: fileManager)
        }
        #expect(isAvailable(file))
        #expect(isAvailable(alias))

        try fileManager.removeItem(at: file)
        #expect(!isAvailable(file))
        #expect(!isAvailable(alias))

        try fileManager.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(!isAvailable(file))
        #expect(!isAvailable(alias))
    }

    @Test("HTML открывается в браузере, остальное нет")
    func browserOnlyForHTML() {
        #expect(TurnArtifactsLogic.opensInBrowser("index.html"))
        #expect(TurnArtifactsLogic.opensInBrowser("A.HTM"))
        #expect(!TurnArtifactsLogic.opensInBrowser("main.swift"))
        #expect(!TurnArtifactsLogic.opensInBrowser("data.json"))
    }
}
