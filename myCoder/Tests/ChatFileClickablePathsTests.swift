import Testing
import Foundation
import AppKit
@testable import myCoder

/// Пути и имена файлов в обычном тексте ответа (не только в inline-коде)
/// получают `.chatFilePath` и становятся кликабельными: клик открывает меню
/// «Открыть с помощью / Показать в Finder» (user request 2026-10-31).
@MainActor
@Suite("Кликабельные пути в тексте ответа")
struct ChatFileClickablePathsTests {

    private func makeProject() throws -> (URL, String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clickpaths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "import Foundation\nfinal class A {}"
            .write(to: root.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "let x = 1"
            .write(to: root.appendingPathComponent("Sources/App.swift"), atomically: true, encoding: .utf8)
        return (root, root.path)
    }

    @Test("Путь посреди обычного текста помечается chatFilePath")
    func plainTextPathGetsAttribute() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Посмотри файл Sources/App.swift и скажи, что там."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )

        var found: String?
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let path = value as? String { found = path }
        }
        #expect(found != nil, "путь в обычном тексте должен быть кликабельным")
        #expect(found?.hasSuffix("Sources/App.swift") == true)
        #expect(FileManager.default.fileExists(atPath: found ?? ""))
    }

    @Test("Путь в скобках кликабелен, скобки остаются обычным текстом")
    func parenthesizedPathGetsAttributeOnCoreOnly() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        // Реальный случай из плана цели: (docs/EXPLOITS_BOOK_RU.html, ...)
        let text = "Смотри (Sources/App.swift), потом скажи."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var foundRange: NSRange?
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if value as? String != nil { foundRange = range }
        }
        #expect(foundRange != nil, "путь в скобках должен быть кликабельным")
        if let foundRange {
            let core = attributed.attributedSubstring(from: foundRange).string
            #expect(core == "Sources/App.swift", "ссылка ровно на ядро без скобок, получено: \(core)")
        }
    }

    @Test("Long plain spans preserve text and exact link attribute ranges")
    func coalescedPlainSpansPreserveLinkAttributes() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        // The project contains only its two sample files and Sources folder.
        // Every repeated ordinary word is therefore an unresolved token.
        let prefix = String(repeating: "обычный🙂 текст\t", count: 500)
        let schemePath = "/tmp/mycoder-markdown-fixture-\(UUID().uuidString).txt"
        let text = prefix + " (Sources/App.swift),  привет🙂\tApp.swift. «mycoder-file:\(schemePath)» хвост"
        let expected = prefix + " (Sources/App.swift),  привет🙂\tApp.swift. «\(schemePath)» хвост"
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        try #require(attributed.string == expected)
        try #require(attributed.length == (expected as NSString).length)

        let expectedNS = expected as NSString
        let first = expectedNS.range(of: "Sources/App.swift")
        let nextStart = NSMaxRange(first)
        let second = expectedNS.range(
            of: "App.swift", options: [],
            range: NSRange(location: nextStart, length: expectedNS.length - nextStart)
        )
        let third = expectedNS.range(of: schemePath)
        let expectedRanges = [first, second, third]
        let expectedPaths = [
            root.appendingPathComponent("Sources/App.swift").standardizedFileURL.path,
            root.appendingPathComponent("App.swift").standardizedFileURL.path,
            schemePath
        ]

        let fullRange = NSRange(location: 0, length: attributed.length)
        var pathRanges: [NSRange] = []
        var linkedPaths: [String] = []
        attributed.enumerateAttribute(.chatFilePath, in: fullRange) { value, range, _ in
            if let path = value as? String {
                pathRanges.append(range)
                linkedPaths.append(path)
            }
        }
        #expect(pathRanges == expectedRanges)
        #expect(linkedPaths == expectedPaths)

        var linkRanges: [NSRange] = []
        var linkDestinations: [String] = []
        attributed.enumerateAttribute(.link, in: fullRange) { value, range, _ in
            if let value {
                linkRanges.append(range)
                linkDestinations.append(ChatFileLinkLogic.path(fromLink: value) ?? "")
            }
        }
        #expect(linkRanges == expectedRanges)
        #expect(linkDestinations == expectedPaths)

        var underlineRanges: [NSRange] = []
        attributed.enumerateAttribute(.underlineStyle, in: fullRange) { value, range, _ in
            if let style = value as? Int, style == NSUnderlineStyle.single.rawValue {
                underlineRanges.append(range)
            }
        }
        #expect(underlineRanges == expectedRanges)
        let baseFont = try #require(attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let baseColor = try #require(attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        for range in expectedRanges {
            let coreFont = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            #expect(coreFont == baseFont)
            let wrapperIndex = NSMaxRange(range)
            let wrapperColor = attributed.attribute(.foregroundColor, at: wrapperIndex, effectiveRange: nil) as? NSColor
            #expect(wrapperColor == baseColor)
        }
    }

    @Test("Имя файла с расширением из той же папки помечается")
    func relativeFilenameFromProjectRootGetsAttribute() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Изменил App.swift."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var found: String?
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let path = value as? String { found = path }
        }
        #expect(found != nil)
        #expect(FileManager.default.fileExists(atPath: found ?? ""))
        #expect(found == root.appendingPathComponent("App.swift").path)
    }

    @Test("Несуществующие имена не помечаются")
    func nonexistentPathIsNotMarked() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Такого файла нет: Nope.swift, и таких слов тоже: hello world."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var count = 0
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if value as? String != nil { count += 1 }
        }
        #expect(count == 0)
    }

    @Test("Папка из проекта тоже кликабельна")
    func folderIsClickable() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Структура: Sources"
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var found: String?
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let path = value as? String { found = path }
        }
        #expect(found != nil)
        #expect(found == root.appendingPathComponent("Sources").path)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: found ?? "", isDirectory: &isDir))
        #expect(isDir.boolValue)
    }

    @Test("Inline-код по-прежнему помечается")
    func inlineCodeStillGetsAttribute() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Смотри `Sources/App.swift` тут."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var found: String?
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let path = value as? String { found = path }
        }
        #expect(found?.hasSuffix("Sources/App.swift") == true)
    }

    @Test("меню файла доставляется в экранную точку с нужными пунктами")
    func fileMenuIsDeliveredAtScreenPoint() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-file-menu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("note.txt")
        try "note".write(to: file, atomically: true, encoding: .utf8)

        let coordinator = FileOpenMenuCoordinator()
        coordinator.localize = { LocalizationRuntime.t($0, language: .english) }
        var capturedMenu: NSMenu?
        var capturedPoint: NSPoint?
        coordinator.menuPresenter = { menu, point in
            capturedMenu = menu
            capturedPoint = point
        }
        coordinator.applicationCandidates = { _ in (default: nil, others: []) }
        let point = ChatFileLinkLogic.screenPoint(
            windowOrigin: NSPoint(x: 120, y: 200), inWindow: NSPoint(x: 30, y: 45))
        coordinator.presentOpenWithMenu(for: file.path, at: point)

        #expect(capturedPoint == point)
        let titles = capturedMenu?.items.map(\.title) ?? []
        #expect(titles == ["Open With", "Reveal in Finder", "Open Containing Folder",
                           "Quick Look", "Open in Terminal", "", "Copy Name", "Copy Path"])
        let submenuTitles = capturedMenu?.items.first?.submenu?.items.map(\.title) ?? []
        #expect(submenuTitles == ["Open with — Default application",
                                   "Open in Internal Browser", "", "Choose App…"])

        coordinator.presentOpenWithMenu(for: root.path, at: point)
        let dirTitles = capturedMenu?.items.map(\.title) ?? []
        #expect(dirTitles == ["Open in Finder", "Reveal in Finder", "Open in Terminal",
                              "", "Copy Name", "Copy Path"])
    }

    @Test("меню файла использует переданную русскую локализацию без глобального языка")
    func fileMenuUsesExplicitRussianLocalization() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-file-menu-ru-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("note.txt")
        try "note".write(to: file, atomically: true, encoding: .utf8)

        let coordinator = FileOpenMenuCoordinator()
        coordinator.localize = { LocalizationRuntime.t($0, language: .russian) }
        coordinator.applicationCandidates = { _ in (default: nil, others: []) }
        var capturedMenu: NSMenu?
        coordinator.menuPresenter = { menu, _ in capturedMenu = menu }

        coordinator.presentOpenWithMenu(for: file.path, at: .zero)
        #expect(capturedMenu?.items.map(\.title) == [
            "Открыть с помощью", "Показать в Finder", "Открыть содержащую папку",
            "Быстрый просмотр", "Открыть в терминале", "", "Копировать имя", "Копировать путь"
        ])
        let submenuTitles = capturedMenu?.items.first?.submenu?.items.map(\.title) ?? []
        #expect(submenuTitles == [
            "Открыть в — Приложение по умолчанию", "Открыть во внутреннем браузере", "", "Выбрать приложение…"
        ])

        coordinator.presentOpenWithMenu(for: root.path, at: .zero)
        #expect(capturedMenu?.items.map(\.title) == [
            "Открыть в Finder", "Показать в Finder", "Открыть в терминале", "", "Копировать имя", "Копировать путь"
        ])
    }

    @Test("Меню: относительный путь только внутри проекта; приложения дедуплицированы")
    func menuRelativePathAndDedupedApps() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-file-menu-rel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Sources/App.swift")
        try "let x = 1".write(to: file, atomically: true, encoding: .utf8)

        let coordinator = FileOpenMenuCoordinator()
        coordinator.localize = { LocalizationRuntime.t($0, language: .english) }
        coordinator.projectRoot = root.path
        var capturedMenu: NSMenu?
        coordinator.menuPresenter = { menu, _ in capturedMenu = menu }
        // Одно приложение дважды разными путями — в подменю должно быть одно.
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        coordinator.applicationCandidates = { _ in (default: safari, others: [safari, textEdit, textEdit]) }

        coordinator.presentOpenWithMenu(for: file.path, at: .zero)
        let titles = capturedMenu?.items.map(\.title) ?? []
        #expect(titles.contains("Copy Relative Path"), "ожидался относительный путь: \(titles)")
        let submenuTitles = capturedMenu?.items.first?.submenu?.items.map(\.title) ?? []
        #expect(submenuTitles.filter { $0 == "TextEdit" }.count == 1,
                "дубли приложений убраны: \(submenuTitles)")
        // .swift не предпросматривается внутренним браузером.
        #expect(!submenuTitles.contains("Open in Internal Browser"))
    }

    @Test("Разрешённый путь визуально подчёркнут (ссылка видна)")
    func resolvedPathIsVisiblyUnderlined() throws {
        let (root, projectRoot) = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let text = "Смотри Sources/App.swift."
        let attributed = MarkdownAttributedStringBuilder.build(
            text: text,
            fontSize: 14,
            textColor: .primary,
            projectRoot: projectRoot
        )
        var underlinedRange: NSRange?
        var hasPath = false
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if value as? String != nil {
                hasPath = true
                underlinedRange = range
            }
        }
        #expect(hasPath)
        let underlineRange = try #require(underlinedRange)
        let underline = attributed.attribute(
            .underlineStyle,
            at: underlineRange.location,
            effectiveRange: nil
        ) as? Int
        #expect(underline == NSUnderlineStyle.single.rawValue)
    }
}
