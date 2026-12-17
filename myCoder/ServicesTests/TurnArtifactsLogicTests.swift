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

    @Test("Живой web-чат присылает аргументы как key=value — файл всё равно находится")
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

    @Test("HTML открывается в браузере, остальное нет")
    func browserOnlyForHTML() {
        #expect(TurnArtifactsLogic.opensInBrowser("index.html"))
        #expect(TurnArtifactsLogic.opensInBrowser("A.HTM"))
        #expect(!TurnArtifactsLogic.opensInBrowser("main.swift"))
        #expect(!TurnArtifactsLogic.opensInBrowser("data.json"))
    }
}
