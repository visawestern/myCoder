import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Действия над результатом хода")
struct TurnArtifactActionLogicTests {
    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-action-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Успешный явный результат сохраняет Unicode-путь, исчезнувший не открывается")
    func checksEachClickAfterRendering() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "мой отчёт.html"
        let url = root.appendingPathComponent(path)
        try Data("<p>synthetic</p>".utf8).write(to: url)
        let event = MessagePartContent.toolCall(
            name: "write_file", args: #"{"path":"мой отчёт.html"}"#, result: "ok", callID: "fixture")
        let artifact = try #require(TurnArtifactsLogic.artifacts(from: [event], projectRoot: root.path).first)
        #expect(TurnArtifactActionLogic.availableURL(for: artifact, projectRoot: root.path) == url)

        var calls: [URL] = []
        let open: (URL) -> Void = { calls.append($0) }
        let reveal: (URL) -> Void = { calls.append($0) }
        let save: (URL) -> Void = { calls.append($0) }
        for action in [open, reveal, save] {
            TurnArtifactActionLogic.perform(artifact, projectRoot: root.path, action: action)
        }
        #expect(calls == [url, url, url])

        try FileManager.default.removeItem(at: url)
        for action in [open, reveal, save] {
            TurnArtifactActionLogic.perform(artifact, projectRoot: root.path, action: action)
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        for action in [open, reveal, save] {
            TurnArtifactActionLogic.perform(artifact, projectRoot: root.path, action: action)
        }
        #expect(calls == [url, url, url])
        #expect(TurnArtifactActionLogic.availableURL(for: artifact, projectRoot: root.path) == nil)
    }

    @Test("Кнопка HTML берёт браузер по HTTPS, а открывает точный локальный файл")
    func browserActionUsesDefaultWebHandler() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Мой отчёт #2.HTM"
        let file = root.appendingPathComponent(path)
        try Data("<!doctype html><title>local fixture</title>".utf8).write(to: file)
        let event = MessagePartContent.toolCall(
            name: "write_file", args: #"{"path":"Мой отчёт #2.HTM"}"#, result: "ok", callID: "fixture")
        let artifact = try #require(TurnArtifactsLogic.artifacts(from: [event], projectRoot: root.path).first)
        let browser = URL(fileURLWithPath: "/Applications/Fixture Browser.app")
        let editor = URL(fileURLWithPath: "/Applications/Fixture Editor.app")
        var queries: [URL] = []
        var opened: [[URL]] = []
        let action: (URL) -> Void = { url in
            TurnArtifactActionLogic.openInBrowser(fileURL: url, handler: { candidate in
                queries.append(candidate)
                return candidate.scheme == "https" ? browser : editor
            }, open: { file, app in opened.append([file, app]) })
        }

        TurnArtifactActionLogic.perform(artifact, projectRoot: root.path, action: action)
        #expect(queries.map(\.scheme) == ["https"])
        #expect(opened == [[file, browser]])

        try FileManager.default.removeItem(at: file)
        TurnArtifactActionLogic.perform(artifact, projectRoot: root.path, action: action)
        #expect(queries.count == 1)
        #expect(opened.count == 1)
    }

    @Test("Отсутствие браузера не отправляет файл в редактор; другие пути не запрашивают обработчик")
    func browserActionDoesNotFallBack() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let html = root.appendingPathComponent("page.html")
        let text = root.appendingPathComponent("readme.txt")
        try Data().write(to: html)
        try Data().write(to: text)
        let remote = try #require(URL(string: "https://example.invalid/page.html"))
        var queries: [URL] = []
        var opened = 0
        for url in [html, text, remote] {
            TurnArtifactActionLogic.openInBrowser(fileURL: url, handler: { candidate in
                queries.append(candidate)
                return nil
            }, open: { _, _ in opened += 1 })
        }
        #expect(queries.map(\.scheme) == ["https"])
        #expect(opened == 0)
    }

    @Test("Подтверждённая копия байт-в-байт; исчезнувший источник не меняет назначение")
    func saveChecksFileAfterDestinationChoice() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("файл с пробелом.txt")
        let destination = root.appendingPathComponent("копия.txt")
        let payload = Data([0x00, 0x11, 0xFE, 0xFF])
        try payload.write(to: source)

        try TurnArtifactActionLogic.saveCopy(from: source, to: source)
        #expect(try Data(contentsOf: source) == payload)
        try TurnArtifactActionLogic.saveCopy(from: source, to: destination)
        #expect(try Data(contentsOf: destination) == payload)

        try FileManager.default.removeItem(at: source)
        try TurnArtifactActionLogic.saveCopy(from: source, to: destination)
        #expect(try Data(contentsOf: destination) == payload)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try TurnArtifactActionLogic.saveCopy(from: source, to: destination)
        #expect(try Data(contentsOf: destination) == payload)
    }

    @Test("Shell: буквальные кавычки остаются частью имени, соседний файл не открывается")
    func alreadyParsedShellPathRetainsLiteralQuotes() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let quotedName = "'мой отчёт.txt'"
        let exact = root.appendingPathComponent(quotedName)
        let unrelated = root.appendingPathComponent("мой отчёт.txt")
        try Data("exact file".utf8).write(to: exact)
        try Data("unrelated file".utf8).write(to: unrelated)
        let command = #"touch "'мой отчёт.txt'""#
        #expect(ShellCreatedFilesLogic.candidatePaths(in: command, homeDirectory: root.path) == [quotedName])
        let event = MessagePartContent.toolCall(
            name: "run_command", args: NativeToolCall.jsonArguments(["command": command]),
            result: "(exit 0)", callID: "fixture")
        let artifact = try #require(TurnArtifactsLogic.artifacts(from: [event], projectRoot: root.path).first)
        #expect(artifact.path == quotedName)
        var opened: [URL] = []
        TurnArtifactActionLogic.perform(artifact, projectRoot: root.path) { opened.append($0) }
        #expect(opened == [exact])
        if let chosen = opened.first {
            #expect(try Data(contentsOf: chosen) == Data("exact file".utf8))
        }
        try FileManager.default.removeItem(at: exact)
        #expect(TurnArtifactsLogic.artifacts(from: [event], projectRoot: root.path).isEmpty)
        TurnArtifactActionLogic.perform(artifact, projectRoot: root.path) { opened.append($0) }
        #expect(opened == [exact])
        #expect(try Data(contentsOf: unrelated) == Data("unrelated file".utf8))
    }
}
