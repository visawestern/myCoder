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
}
