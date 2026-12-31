import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Chat file open logic")
struct ChatFileOpenLogicTests {

    @Test("Path-like tokens are recognized")
    func pathLikeTokens() {
        #expect(ChatFileOpenLogic.looksLikeFilePath("src/main.swift"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("/Users/apple/project/file.txt"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("~/Documents/report.pdf"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("README.md"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("package.json"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("./build/app"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("../notes.org"))
    }

    @Test("Non-path tokens are rejected")
    func nonPathTokens() {
        #expect(!ChatFileOpenLogic.looksLikeFilePath("https://example.com/file.txt"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("mailto:user@example.com"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("hello"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath(""))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("main"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("very_long_identifier_without_extension"))
    }

    @Test("Standalone html file from a model answer is recognized and resolves")
    func standaloneHTMLFile() {
        // Ответ модели: «рабочий aquarium_3d.html» — голое имя с расширением.
        #expect(ChatFileOpenLogic.looksLikeFilePath("aquarium_3d.html"))
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("chat-open-html-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("aquarium_3d.html")
        try? Data("<html></html>".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ChatFileOpenLogic.resolveFilePath("aquarium_3d.html", projectRoot: root.path) == file.path)
        // Несуществующий файл не резолвится — никаких ложных ссылок.
        #expect(ChatFileOpenLogic.resolveFilePath("aquarium_3d.html", projectRoot: nil) == nil)
    }

    @Test("Absolute paths resolve when the file exists")
    func absoluteResolution() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("chat-open-\(UUID().uuidString).txt")
        try? Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ChatFileOpenLogic.resolveFilePath(url.path, projectRoot: nil) == url.path)
        #expect(ChatFileOpenLogic.resolveFilePath("/nonexistent/\(UUID().uuidString).txt", projectRoot: nil) == nil)
    }

    @Test("Relative paths resolve against the project root")
    func relativeResolution() throws {
        let id = UUID().uuidString
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("chat-open-root-\(id)")
        let relativePath = "docs/relative-fixture-\(id).md"
        let file = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove the isolated path fixture") }
        }
        try Data("x".utf8).write(to: file)

        #expect(ChatFileOpenLogic.resolveFilePath(relativePath, projectRoot: root.path) == file.path)
        #expect(ChatFileOpenLogic.resolveFilePath(relativePath, projectRoot: nil) == nil)
        #expect(ChatFileOpenLogic.resolveFilePath("missing.md", projectRoot: root.path) == nil)
    }

    @Test("Tilde paths expand to the explicit fixture home before the project root")
    func tildeResolution() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-open-home-\(UUID().uuidString)", isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove the isolated tilde fixture") }
        }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let file = home.appendingPathComponent("docs/report.txt")
        let decoy = project.appendingPathComponent("docs/report.txt")
        for url in [file, decoy] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: url)
        }

        #expect(ChatFileOpenLogic.resolveFilePath("~", projectRoot: project.path, homeDirectory: home) == home.path)
        #expect(ChatFileOpenLogic.resolveFilePath("~/docs/report.txt.", projectRoot: project.path, homeDirectory: home) == file.path)
        #expect(ChatFileOpenLogic.resolveFilePath("docs/report.txt", projectRoot: project.path, homeDirectory: home) == decoy.path)
        #expect(ChatFileOpenLogic.resolveFilePath("~/docs/missing.txt", projectRoot: project.path, homeDirectory: home) == nil)
        #expect(ChatFileOpenLogic.resolveFilePath("~another-account/docs/report.txt", projectRoot: project.path, homeDirectory: home) == nil)
    }

    @Test("Default application is ordered first without duplicates")
    func applicationOrdering() {
        let a = URL(fileURLWithPath: "/Applications/A.app")
        let b = URL(fileURLWithPath: "/Applications/B.app")
        let c = URL(fileURLWithPath: "/Applications/C.app")
        #expect(ChatFileOpenLogic.orderedApplications(default: b, candidates: [a, b, c]) == [b, a, c])
        #expect(ChatFileOpenLogic.orderedApplications(default: nil, candidates: [a, a, b]) == [a, b])
        #expect(ChatFileOpenLogic.orderedApplications(default: nil, candidates: []).isEmpty)
    }

    @Test("Application names are readable")
    func applicationNames() {
        #expect(ChatFileOpenLogic.applicationName(at: URL(fileURLWithPath: "/Applications/Xcode.app")) == "Xcode")
        #expect(ChatFileOpenLogic.applicationName(at: URL(fileURLWithPath: "/Applications/Safari.app")) == "Safari")
    }
}
