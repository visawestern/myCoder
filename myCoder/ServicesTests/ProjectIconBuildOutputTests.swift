import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Логотип проекта из того, что проект собирает: Xcode AppIcon, dist/build,
/// готовые .app. Источники проекта (корень, assets…) остаются в приоритете.
@Suite("ProjectIconDiscovery — логотип из сборки")
struct ProjectIconBuildOutputTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("icon-build-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ url: URL, bytes: Int = 4) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    @Test("dist/favicon.png находится, когда в исходниках иконки нет")
    func distFavicon() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("dist/favicon.png"))
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path)?.lastPathComponent == "favicon.png")
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path)?
            .deletingLastPathComponent().lastPathComponent == "dist")
    }

    @Test("иконка исходников важнее иконки сборки")
    func sourceWins() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("build/logo.png"))
        try write(root.appendingPathComponent("public/logo.png"))
        let found = try #require(ProjectIconDiscovery.iconURL(forProjectAt: root.path))
        #expect(found.deletingLastPathComponent().lastPathComponent == "public")
    }

    @Test("готовое .app в build: иконка из CFBundleIconFile без расширения")
    func appBundleFromPlist() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("build/Demo.app/Contents")
        try write(contents.appendingPathComponent("Resources/Other.icns"))
        try write(contents.appendingPathComponent("Resources/AppIcon.icns"))
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        NSDictionary(dictionary: ["CFBundleIconFile": "AppIcon"])
            .write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path)?.lastPathComponent == "AppIcon.icns")
    }

    @Test(".app без Info.plist: первый .icns в Resources")
    func appBundleWithoutPlist() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent("Demo.app/Contents/Resources/icon.icns"))
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path)?.lastPathComponent == "icon.icns")
    }

    @Test("Xcode AppIcon.appiconset: берётся самая крупная PNG")
    func xcodeAppIconLargest() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = root.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset")
        try write(set.appendingPathComponent("icon-16.png"), bytes: 10)
        try write(set.appendingPathComponent("icon-1024.png"), bytes: 500)
        try write(set.appendingPathComponent("Contents.json"), bytes: 900)
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path)?.lastPathComponent == "icon-1024.png")
    }

    @Test("node_modules и прочие зависимости не просматриваются")
    func dependenciesIgnored() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root.appendingPathComponent(
            "node_modules/Assets.xcassets/AppIcon.appiconset/icon.png"))
        try write(root.appendingPathComponent("node_modules/dist/favicon.png"))
        try write(root.appendingPathComponent("dist/deep/favicon.png"))
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: root.path) == nil)
    }
}
