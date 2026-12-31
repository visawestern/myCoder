import AppKit
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `AppWindowCapture`: захват собственного окна приложения тремя
/// стратегиями (cacheDisplay → layerRender → pdfRender) с проверкой на
/// «пустоту» (`isBlank` — однотонный/прозрачный кадр не считается успехом),
/// запись PNG, `defaultURL`, guard'ы (нет окна/маленький размер).
///
/// Фикстуры — настоящие NSWindow/NSView без показа, фокуса или активации:
/// cacheDisplay/layerRender/dataWithPDF рендерят реальные пиксели.
/// Положительная проверка выбора окна в фокусе остаётся отдельно, по opt-in.
@MainActor
@Suite("AppWindowCapture — скриншот своего окна")
struct AppWindowCaptureTests {

    private func makeWindow(
        width: CGFloat = 400, height: CGFloat = 300,
        content: NSView? = nil
    ) throws -> NSWindow {
        try WindowCaptureTestFixture.make(width: width, height: height,
                                         title: "Capture fixture", content: content)
    }

    // MARK: - guards

    @Test("frontWindow: headless — nil (NSApp-guard, прод-баг 2026-11-17)")
    func frontWindowHeadless() {
        // В SwiftPM-процессе NSApp появляется после NSApplication.shared,
        // но окон приложения нет — frontWindow отдаёт nil вместо краша.
        let front = AppWindowCapture.frontWindow()
        // Headless → nil; если окно есть (параллельный AppKit-тест), оно видимо.
        #expect(front == nil || front?.isVisible == true)
    }

    @Test("capture: без окна и с крошечным видом — nil")
    func captureGuards() throws {
        #expect(AppWindowCapture.captureResolvedWindow(nil) == nil)
        let tiny = try makeWindow(width: 1, height: 1)
        defer { WindowCaptureTestFixture.close(tiny) }
        let content = try #require(tiny.contentView)
        try #require(content.bounds.width <= 1 && content.bounds.height <= 1)
        #expect(AppWindowCapture.captureResolvedWindow(tiny) == nil)
        try WindowCaptureTestFixture.requireUnordered(tiny)
    }

    // MARK: - happy path

    @Test("capture: окно с содержимым — Shot с методом и размерами")
    func capturePainted() throws {
        let window = try makeWindow()
        defer { WindowCaptureTestFixture.close(window) }
        // Exercise the normal explicit-window entry, not a substitute capture provider.
        try #require(AppWindowCapture.captureProvider == nil)
        let shot = try #require(AppWindowCapture.capture(window: window))
        try WindowCaptureTestFixture.requireUnordered(window)
        try WindowCaptureTestFixture.requireTwoColorPNG(shot.pngData, atLeast: 400, height: 300)
        #expect(shot.pngData.isEmpty == false)
        #expect(shot.width >= 400, "пиксели из rep: \(shot.width)")
        #expect(shot.height >= 300)
        #expect(["cacheDisplay", "layerRender", "pdf"].contains(shot.method))
        #expect(shot.windowTitle == "Capture fixture")
        #expect(shot.pointSize.width > 1)
        // PNG-магия в начале данных.
        #expect(shot.pngData.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    @Test("capture: пустой вид (без рисования) — isBlank рубит все стратегии → nil")
    func captureBlankView() throws {
        let window = try makeWindow(content: NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300)))
        defer { WindowCaptureTestFixture.close(window) }
        // Прозрачный/однотонный кадр: cacheDisplay→blank, pdf→blank.
        #expect(AppWindowCapture.captureResolvedWindow(window) == nil)
        try WindowCaptureTestFixture.requireUnordered(window)
    }

    // MARK: - write / defaultURL

    @Test("write: PNG на диск + atomic; невалитный путь — бросок")
    func writeShot() throws {
        let window = try makeWindow()
        defer { WindowCaptureTestFixture.close(window) }
        let shot = try #require(AppWindowCapture.captureResolvedWindow(window))
        try WindowCaptureTestFixture.requireTwoColorPNG(shot.pngData, atLeast: 400, height: 300)
        try WindowCaptureTestFixture.requireUnordered(window)

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: destination) }
        try AppWindowCapture.write(shot, to: destination)
        let onDisk = try Data(contentsOf: destination)
        #expect(onDisk == shot.pngData)

        // Запись в «файл вместо каталога» — честный throw.
        let blocked = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-shot-block-\(UUID().uuidString)")
        try Data("not a dir".utf8).write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        #expect(throws: (any Error).self) {
            try AppWindowCapture.write(shot, to: blocked.appendingPathComponent("shot.png"))
        }
    }

    @Test("defaultURL: временный каталог + метка времени (двоеточия заменены)")
    func defaultURLShape() {
        let url = AppWindowCapture.defaultURL()
        #expect(url.lastPathComponent.hasPrefix("mycoder-window-"))
        #expect(url.pathExtension == "png")
        // ISO8601-время в имени не содержит ':' (замена на '-'), иначе путь
        // ломал бы shell-циклы и file URL'ы.
        #expect(!url.lastPathComponent.contains(":"), "ISO-время санитизировано: \(url.lastPathComponent)")
    }
}