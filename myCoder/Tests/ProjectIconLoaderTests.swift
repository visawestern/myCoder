import AppKit
import Foundation
import Testing
@testable import myCoder

/// Эти проверки не монтируют окно и не читают каталог пользователя.
@MainActor
@Suite("ProjectIconLoader — иконки независимых проектов")
struct ProjectIconLoaderTests {
    @Test("Сохранённая иконка выдаётся только своему пути")
    func cachedImageIsScopedToPath() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-icon-cache-\(UUID().uuidString)", isDirectory: true)
        let first = root.appendingPathComponent("first", isDirectory: true)
        let second = root.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        // Фиксированный 1×1 PNG, без обращения к системным ресурсам.
        let onePixelPNG = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="
        ))
        let firstIcon = first.appendingPathComponent("favicon.png")
        try onePixelPNG.write(to: firstIcon)
        let loaded = await ProjectIconLoader.loadIcon(for: first.path)
        let firstImage = try #require(loaded)
        try FileManager.default.removeItem(at: firstIcon)

        let cached = await ProjectIconLoader.loadIcon(for: first.path)
        #expect(cached === firstImage)
        let missing = await ProjectIconLoader.loadIcon(for: second.path)
        #expect(missing == nil)

        try onePixelPNG.write(to: second.appendingPathComponent("favicon.png"))
        let secondLoaded = await ProjectIconLoader.loadIcon(for: second.path)
        let secondImage = try #require(secondLoaded)
        #expect(secondImage !== firstImage)
    }

    @Test("Пустой путь не загружает иконку")
    func emptyPathIsMissing() async {
        let image = await ProjectIconLoader.loadIcon(for: "")
        #expect(image == nil)
    }
}
