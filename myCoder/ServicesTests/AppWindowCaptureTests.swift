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
/// Фикстуры — НАСТОЯЩИЕ NSWindow/NSScrollView-паттерн (как в
/// ChatScrollBridgeInstanceTests): cacheDisplay/layerRender/dataWithPDF
/// исполняются по-настоящему, без стабов.
@MainActor
@Suite("AppWindowCapture — скриншот своего окна")
struct AppWindowCaptureTests {

    /// Вид, который рисует два цвета — не «blank».
    private final class PaintedView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemBlue.setFill()
            bounds.fill()
            NSColor.systemYellow.setFill()
            NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height / 2).fill()
        }
        override var isFlipped: Bool { false }
    }

    private func makeWindow(
        width: CGFloat = 400, height: CGFloat = 300,
        content: NSView? = nil
    ) throws -> NSWindow {
        _ = NSApplication.shared // иначе NSApp == nil и window-scan молчит
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.title = "Capture fixture"
        let view = content ?? PaintedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        return window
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
    func captureGuards() {
        #expect(AppWindowCapture.capture(window: nil) == nil)
        let tiny = try? makeWindow(width: 1, height: 1)
        if let tiny {
            #expect(AppWindowCapture.capture(window: tiny) == nil)
            tiny.orderOut(nil)
            tiny.close()
        }
    }

    // MARK: - happy path

    @Test("capture: окно с содержимым — Shot с методом и размерами")
    func capturePainted() throws {
        let window = try makeWindow()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let shot = try #require(AppWindowCapture.capture(window: window))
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
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        // Прозрачный/однотонный кадр: cacheDisplay→blank, pdf→blank.
        #expect(AppWindowCapture.capture(window: window) == nil)
    }

    // MARK: - write / defaultURL

    @Test("write: PNG на диск + atomic; невалитный путь — бросок")
    func writeShot() throws {
        let window = try makeWindow()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let shot = try #require(AppWindowCapture.capture(window: window))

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