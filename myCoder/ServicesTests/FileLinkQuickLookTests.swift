import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// S11 (owner 2026-12-12): Quick Look и меню пути получали ссылку своей
/// схемы `mycoder-file:/…` вместо обычного пути и ничего не показывали.
struct FileLinkQuickLookTests {
    /// - Input: путь со схемой, file://-адрес и обычный путь.
    /// - Output: во всех случаях обычный абсолютный путь.
    /// - What: меню файла и Quick Look работают с настоящим файлом.
    /// - Dependencies: `ChatFileLinkLogic.plainFilePath`.
    @Test("Ссылка своей схемы и file:// превращаются в обычный путь")
    func plainPathStripsSchemes() {
        #expect(ChatFileLinkLogic.plainFilePath("mycoder-file:/Users/a/p/README.md") == "/Users/a/p/README.md")
        #expect(ChatFileLinkLogic.plainFilePath("file:///Users/a/p/My%20File.md") == "/Users/a/p/My File.md")
        #expect(ChatFileLinkLogic.plainFilePath("/Users/a/p/x.swift") == "/Users/a/p/x.swift")
        #expect(ChatFileLinkLogic.plainFilePath("mycoder-file:/fixtures/Name%20With%20Spaces.md")
            == "/fixtures/Name With Spaces.md")
        #expect(ChatFileLinkLogic.plainFilePath("/fixtures/Name%20With%20Spaces.md")
            == "/fixtures/Name%20With%20Spaces.md")
    }

    /// - Input: markdown-ссылка `mycoder-file:` на существующий файл.
    /// - Output: найден абсолютный путь файла.
    /// - What: раньше в резолвер шла строка со схемой, и ссылка не находилась.
    /// - Dependencies: `MarkdownLinkLogic.resolveFile`, `FileManager`.
    @Test("Markdown-ссылка своей схемы находит файл")
    func schemeMarkdownLinkResolves() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qlcheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("README.md")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let path = file.standardizedFileURL.path
        let resolved = MarkdownLinkLogic.resolveFile("mycoder-file:" + path, projectRoot: nil)
        #expect(resolved.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            == URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    /// - Input: исходники поля ответа и меню файла.
    /// - Output: поле отдаёт Quick Look координатору, меню чистит путь.
    /// - What: защита от возврата иконки «интернет-адрес» в предпросмотре.
    /// - Dependencies: `RepoRoot.sourceText`.
    @Test("Quick Look получает файл, а не ссылку поля ответа")
    func quickLookUsesCoordinatorSource() throws {
        let field = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/SelectableMarkdownTextView.swift")
        #expect(field.contains("override func acceptsPreviewPanelControl"))
        #expect(field.contains("menuCoordinator?.attachPreviewPanel(panel)"))
        let menu = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/FileOpenMenuCoordinator.swift")
        #expect(menu.contains("ChatFileLinkLogic.plainFilePath(rawPath)"))
    }
}
