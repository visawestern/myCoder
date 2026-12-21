import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Результаты хода: файлы из чата (книга, п. 7.4)")
struct TurnArtifactsLogicTests {

    private let root = "/proj"

    private func toolCall(_ name: String, _ args: String, result: String? = "ok") -> MessagePartContent {
        .toolCall(name: name, args: args, result: result, callID: UUID().uuidString)
    }

    /// Проверка существования по набору абсолютных путей (NFC), без диска.
    private func probe(_ existing: Set<String>) -> (String) -> Bool {
        return { path in existing.contains(path.precomposedStringWithCanonicalMapping) }
    }

    private func paths(_ parts: [MessagePartContent],
                       existing: Set<String> = []) -> [String] {
        TurnArtifactsLogic.artifacts(from: parts, projectRoot: root,
                                     homeDirectory: "/Users/me",
                                     fileExists: probe(existing)).map(\.path)
    }

    @Test("Созданные и изменённые файлы собираются без дублей")
    func collectsFilesWithoutDuplicates() {
        let parts: [MessagePartContent] = [
            .text("пишу"),
            toolCall("write_file", #"{"path":"aquarium.html","content":"…"}"#),
            toolCall("edit_file", #"{"path":"aquarium.html","old":"a","new":"b"}"#),
            toolCall("append_file", #"{"path":"notes/readme.md","content":"…"}"#),
        ]
        let artifacts = TurnArtifactsLogic.artifacts(from: parts, projectRoot: root)
        #expect(artifacts.map(\.path) == ["aquarium.html", "notes/readme.md"])
        #expect(artifacts.first?.tool == "write_file")
    }

    @Test("Виртуальные plan-файлы и чужие инструменты не попадают")
    func skipsVirtualAndNonFileTools() {
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"plan://plan.md","content":"…"}"#),
            toolCall("read_file", #"{"path":"a.swift"}"#),
            toolCall("grep", #"{"pattern":"x","path":"b.swift"}"#),
            toolCall("write_file", #"{"path":"   "}"#),
            toolCall("write_file", "не json"),
        ]
        #expect(paths(parts, existing: ["/proj/a.swift", "/proj/b.swift"]).isEmpty)
    }

    @Test("Живой web-чат присылает аргументы как key=value — файл всё равно находится")
    func parsesKeyValueArguments() {
        #expect(TurnArtifactsLogic.arguments("path=aquarium.html content=<html>")
                == ["path": "aquarium.html", "content": "<html>"])
        let parts: [MessagePartContent] = [
            .toolCall(name: "write_file", args: "path=index.html content=x", result: "ok", callID: "1")
        ]
        #expect(paths(parts) == ["index.html"])
    }

    @Test("key=value: путь с пробелами и кириллицей не рвётся, HTML-атрибуты не становятся ключами")
    func keyValuePathWithSpacesAndCyrillic() {
        let raw = "path=Мои отчёты/итог 2026.html content=<p class=x>привет</p>"
        #expect(TurnArtifactsLogic.arguments(raw)
                == ["path": "Мои отчёты/итог 2026.html", "content": "<p class=x>привет</p>"])
        #expect(TurnArtifactsLogic.arguments("foo=1 bar=два слова") == ["foo": "1", "bar": "два слова"])
        #expect(paths([toolCall("write_file", raw)]) == ["Мои отчёты/итог 2026.html"])
    }

    @Test("Проваленные и незавершённые вызовы не считаются результатом хода")
    func skipsFailedAndRunningCalls() {
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"failed.html"}"#, result: "error: cannot write"),
            toolCall("write_file", #"{"path":"denied.html"}"#, result: "Tool was not executed: denied"),
            toolCall("write_file", #"{"path":"running.html"}"#, result: nil),
            toolCall("write_file", #"{"path":"done.html"}"#, result: "ok: wrote 10 chars"),
        ]
        #expect(paths(parts, existing: ["/proj/failed.html", "/proj/denied.html"]) == ["done.html"])
    }

    @Test("Синонимы файловых инструментов разных моделей дают файл")
    func recognisesFileToolSynonyms() {
        let parts: [MessagePartContent] = [
            toolCall("Write", #"{"file_path":"a.md","content":"x"}"#),
            toolCall("create", #"{"filename":"b.md","content":"x"}"#),
            toolCall("edit", #"{"filePath":"c.swift","oldString":"a","newString":"b"}"#),
            toolCall("MultiEdit", #"{"file_path":"d.swift","edits":[]}"#),
            toolCall("notebook_edit", #"{"notebook_path":"e.ipynb"}"#),
            toolCall("str_replace", #"{"path":"f.txt","old_str":"a","new_str":"b"}"#),
        ]
        #expect(paths(parts) == ["a.md", "b.md", "c.swift", "d.swift", "e.ipynb", "f.txt"])
    }

    @Test("Один файл под разными написаниями пути — одна ссылка")
    func normalisesPathSpellings() {
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"site/a b.html"}"#),
            toolCall("edit_file", #"{"path":"/proj/site/a b.html"}"#),
            toolCall("append_file", #"{"path":"./site//a b.html"}"#),
            toolCall("edit_file", #"{"path":"\"site/a b.html\""}"#),
            toolCall("write_file", #"{"path":"file:///proj/site/a%20b.html"}"#),
            toolCall("edit_file", #"{"path":"site/tmp/../a b.html"}"#),
            toolCall("write_file", #"{"path":"/tmp/вне проекта.txt"}"#),
        ]
        #expect(paths(parts) == ["site/a b.html", "/tmp/вне проекта.txt"])
    }

    @Test("Кириллица в NFC и NFD (как отдаёт macOS) — один файл")
    func mergesUnicodeNormalisationForms() {
        let composed = "отч\u{0451}т.md"
        let decomposed = "отче\u{0308}т.md"
        let parts: [MessagePartContent] = [
            toolCall("edit_file", "{\"path\":\"\(decomposed)\"}"),
            toolCall("write_file", "{\"path\":\"\(composed)\"}"),
        ]
        let found = paths(parts)
        #expect(found.count == 1)
        // Строки Swift равны при канонической эквивалентности, поэтому форму
        // проверяем по скалярам: в блоке путь всегда в NFC.
        #expect(found.first.map { Array($0.unicodeScalars) } == Array(composed.unicodeScalars))
    }

    @Test("Нормализация пути: корень, кавычки, выход за корень")
    func normalizedPathEdgeCases() {
        #expect(TurnArtifactsLogic.normalizedPath("/proj", projectRoot: "/proj/") == nil)
        #expect(TurnArtifactsLogic.normalizedPath("'a.txt'", projectRoot: "/proj") == "a.txt")
        #expect(TurnArtifactsLogic.normalizedPath("\"a\"b.txt\"", projectRoot: "/proj") == "\"a\"b.txt\"")
        #expect(TurnArtifactsLogic.normalizedPath("../shared/x.txt", projectRoot: "/proj") == "../shared/x.txt")
        #expect(TurnArtifactsLogic.normalizedPath("/projX/y.txt", projectRoot: "/proj") == "/projX/y.txt")
        #expect(TurnArtifactsLogic.normalizedPath("plan://draft.md", projectRoot: "/proj") == nil)
    }

    @Test("Shell: явно указанные и существующие файлы становятся результатами")
    func shellCreatedFilesThatExist() {
        let command = #"mkdir -p "Мои файлы" && echo hi > "Мои файлы/отчёт 1.txt" && touch notes.md && cp notes.md backup/"#
        let parts: [MessagePartContent] = [
            toolCall("run_command", "{\"command\":\(jsonString(command))}", result: "(нет вывода)\n(exit 0)")
        ]
        let existing: Set<String> = [
            "/proj/Мои файлы/отчёт 1.txt", "/proj/notes.md", "/proj/backup/notes.md",
        ]
        #expect(paths(parts, existing: existing) == ["Мои файлы/отчёт 1.txt", "notes.md", "backup/notes.md"])
    }

    @Test("Shell: несуществующий файл, ненулевой код выхода и ошибка ссылку не дают")
    func shellWithoutConfirmationGivesNothing() {
        let everything: Set<String> = ["/proj/a.txt", "/proj/b.txt"]
        #expect(paths([toolCall("bash", #"{"command":"touch a.txt"}"#, result: "(exit 0)")]).isEmpty)
        #expect(paths([toolCall("bash", #"{"command":"touch a.txt"}"#, result: "denied\n(exit 1)")],
                      existing: everything).isEmpty)
        #expect(paths([toolCall("shell", #"{"cmd":"touch b.txt"}"#, result: "error: blocked")],
                      existing: everything).isEmpty)
        #expect(paths([toolCall("run_command", #"{"command":"touch b.txt"}"#, result: nil)],
                      existing: everything).isEmpty)
    }

    @Test("Shell: путь не задан явно (переменная, шаблон) — ссылки нет")
    func shellImplicitPathsAreIgnored() {
        let parts: [MessagePartContent] = [
            toolCall("run_command", #"{"command":"echo x > $OUT && touch *.txt && python gen.py"}"#,
                     result: "(exit 0)"),
        ]
        #expect(TurnArtifactsLogic.artifacts(from: parts, projectRoot: root,
                                             fileExists: { _ in true }).isEmpty)
    }

    @Test("Shell из живого чата (key=value), отчёт фоновой задачи и Bash-синонимы")
    func shellFromKeyValueAndBackgroundReport() {
        let existing: Set<String> = ["/proj/my out.txt", "/proj/dist/app.zip", "/Users/me/r.txt"]
        let parts: [MessagePartContent] = [
            toolCall("run_command", #"command=echo hi > "my out.txt" background=false"#,
                     result: "(exit 0)"),
            toolCall("background_result", #"{"background":"true","command":"cd dist && zip -r app src"}"#,
                     result: "adding: src\n(exit 0)"),
            toolCall("Bash", #"{"command":"cp my\\ out.txt ~/r.txt"}"#, result: "(exit 0)"),
        ]
        #expect(paths(parts, existing: existing) == ["my out.txt", "dist/app.zip", "/Users/me/r.txt"])
    }

    @Test("Патч: добавленные и изменённые файлы, переименование и удаление")
    func patchToolPaths() {
        let patch = "*** Begin Patch\n*** Add File: docs/новый файл.md\n+++ не путь\n"
            + "*** Update File: a.swift\n*** Move to: b.swift\n*** Delete File: c.swift\n*** End Patch"
        #expect(TurnArtifactsLogic.patchPaths(patch) == ["docs/новый файл.md", "b.swift"])
        let diff = "--- a/src/x.swift\n+++ b/src/x.swift\t2026-12-20\n--- a/old.txt\n+++ /dev/null\n"
        #expect(TurnArtifactsLogic.patchPaths(diff) == ["src/x.swift"])
        let parts: [MessagePartContent] = [
            toolCall("apply_patch", "{\"input\":\(jsonString(patch))}"),
            toolCall("apply_patch", "{\"input\":\(jsonString(diff))}", result: "error: hunk failed"),
        ]
        #expect(paths(parts) == ["docs/новый файл.md", "b.swift"])
    }

    @Test("Код выхода shell: (exit 0) и вывод без кода — успех, ненулевой — провал")
    func shellExitCodes() {
        #expect(TurnArtifactsLogic.shellSucceeded("done\n(exit 0)"))
        #expect(TurnArtifactsLogic.shellSucceeded("background task started id=1"))
        #expect(TurnArtifactsLogic.shellSucceeded("plain output (see docs)"))
        #expect(!TurnArtifactsLogic.shellSucceeded("partial\n(exit -15)"))
        #expect(!TurnArtifactsLogic.shellSucceeded("(exit 2)"))
        #expect(!TurnArtifactsLogic.shellSucceeded("error: command refused"))
    }

    @Test("На диске: файл с пробелами и кириллицей из shell открывается, проваленная запись — нет")
    func realDiskShellFileWithSpacesAndCyrillic() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifacts-shell-\(UUID().uuidString)", isDirectory: true)
        let folder = rootURL.appendingPathComponent("Папка с пробелом", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { removeTemporaryDirectory(rootURL) }
        try "x".write(to: folder.appendingPathComponent("итог отчёт.html"), atomically: true, encoding: .utf8)
        let parts: [MessagePartContent] = [
            toolCall("run_command", #"{"command":"printf x > \"Папка с пробелом/итог отчёт.html\""}"#,
                     result: "(exit 0)"),
            toolCall("run_command", #"{"command":"touch \"Папка с пробелом/нет файла.txt\""}"#,
                     result: "(exit 0)"),
            toolCall("write_file", #"{"path":"Папка с пробелом/сломано.html"}"#,
                     result: "error: disk full"),
            toolCall("run_command", #"{"command":"echo > \"Папка с пробелом\""}"#, result: "(exit 0)"),
        ]
        let artifacts = TurnArtifactsLogic.artifacts(from: parts, projectRoot: rootURL.path)
        #expect(artifacts.map(\.path) == ["Папка с пробелом/итог отчёт.html"])
        let path = try #require(artifacts.first?.path)
        #expect(TurnArtifactsLogic.exists(path: path, projectRoot: rootURL.path))
        #expect(TurnArtifactsLogic.opensInBrowser(path))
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
        #expect(relative == "docs/plan.md")
        let outside = root.deletingLastPathComponent()
        let link = root.appendingPathComponent("external")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(executor.redirectRelativePath(for: link.appendingPathComponent("plan.md").path) == nil)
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

    @Test("Путь разрешается от корня проекта, существование проверяется")
    func resolvesAndChecksExistence() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { removeTemporaryDirectory(rootURL) }
        let file = rootURL.appendingPathComponent("out.html")
        try "<html></html>".write(to: file, atomically: true, encoding: .utf8)

        #expect(TurnArtifactsLogic.exists(path: "out.html", projectRoot: rootURL.path))
        #expect(!TurnArtifactsLogic.exists(path: "missing.html", projectRoot: rootURL.path))
        #expect(TurnArtifactsLogic.url(for: "out.html", projectRoot: rootURL.path).path == file.path)
        #expect(TurnArtifactsLogic.url(for: "/abs/x.swift", projectRoot: rootURL.path).path == "/abs/x.swift")
        #expect(TurnArtifactsLogic.isExistingFile(file.path))
        #expect(!TurnArtifactsLogic.isExistingFile(rootURL.path))
    }

    @Test("HTML открывается в браузере, остальное нет")
    func browserOnlyForHTML() {
        #expect(TurnArtifactsLogic.opensInBrowser("index.html"))
        #expect(TurnArtifactsLogic.opensInBrowser("A.HTM"))
        #expect(!TurnArtifactsLogic.opensInBrowser("main.swift"))
        #expect(!TurnArtifactsLogic.opensInBrowser("data.json"))
    }

    /// JSON-строка с экранированием (для команд с кавычками и переводами строк).
    private func jsonString(_ text: String) -> String {
        do {
            let data = try JSONSerialization.data(withJSONObject: [text], options: [])
            let array = String(decoding: data, as: UTF8.self)
            return String(array.dropFirst().dropLast())
        } catch {
            Issue.record("JSON encoding failed: \(error)")
            return "\"\""
        }
    }

    /// Удаляет временную папку теста; ошибка удаления видна в отчёте теста.
    private func removeTemporaryDirectory(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Issue.record("cleanup failed: \(error)")
        }
    }
}
