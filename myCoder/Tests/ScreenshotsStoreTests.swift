import AppKit
import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `ScreenshotsStore`: единый путь «скриншот своего окна → папка
/// `~/myCoderScreenshots`» — captureAndSave (успех с настоящим окном-фикстурой
/// + честный `captureFailed` в headless), list (пусто/seed PNG/сортировка
/// newest-first/фильтр не-PNG/metadata из resourceValues), reveal, directory,
/// ShotInfo.dictionary + Error.localizedDescription.
@MainActor
@Suite("ScreenshotsStore — скриншоты окна в папку")
struct ScreenshotsStoreTests {

    private final class PaintedView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemGreen.setFill()
            bounds.fill()
            NSColor.systemOrange.setFill()
            NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height / 2).fill()
        }
        override var isFlipped: Bool { false }
    }

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-shots-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeFrontWindow() throws -> NSWindow {
        _ = NSApplication.shared // иначе NSApp == nil и frontWindow молчит
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 260),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.title = "Shots fixture"
        window.contentView = PaintedView(frame: NSRect(x: 0, y: 0, width: 360, height: 260))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        return window
    }

    // MARK: - directory / ShotInfo / Error

    @Test("directory: home → myCoderScreenshots")
    func directoryShape() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(ScreenshotsStore.directory(homeDirectory: home).lastPathComponent == "myCoderScreenshots")
        #expect(ScreenshotsStore.directory(homeDirectory: home).path.hasPrefix(home.path))
    }

    @Test("ShotInfo.dictionary + Error.localizedDescription")
    func shotInfoAndError() {
        let info = ScreenshotsStore.ShotInfo(
            path: "/tmp/shot.png", width: 10, height: 20, method: "cacheDisplay",
            windowTitle: "W", bytes: 42)
        let dict = info.dictionary
        #expect(dict["path"] as? String == "/tmp/shot.png")
        #expect(dict["width"] as? Int == 10)
        #expect(dict["bytes"] as? Int == 42)
        #expect(dict["windowTitle"] as? String == "W")

        let error = ScreenshotsStore.Error.captureFailed
        #expect(error.errorDescription == "No visible window content to capture")
    }

    // MARK: - captureAndSave

    @Test("captureAndSave: headless без окна — честный captureFailed")
    func captureFailsHeadless() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // В SwiftPM-процессе окон приложения нет — capture() отдаёт nil. Если
        // параллельная suite'а оставила живое окно — контракт тоже честный
        // (capture succeeded), поэтому принимаем оба исхода без Issue.record.
        do {
            let info = try ScreenshotsStore.captureAndSave(homeDirectory: home)
            #expect(info.bytes > 0)
            #expect(FileManager.default.fileExists(atPath: info.path))
        } catch let error as ScreenshotsStore.Error {
            #expect(error == .captureFailed)
            // Каталог скриншотов не создан при отказе.
            #expect(FileManager.default.fileExists(
                atPath: ScreenshotsStore.directory(homeDirectory: home).path) == false)
        }
    }

    @Test("captureAndSave: настоящее окно — PNG в папке + метаданные")
    func captureSavesRealWindow() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let window = try makeFrontWindow()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        let info = try ScreenshotsStore.captureAndSave(homeDirectory: home)
        #expect(info.method == "cacheDisplay" || info.method == "layerRender" || info.method == "pdf")
        #expect(info.width >= 360)
        #expect(info.height >= 260)
        #expect(info.windowTitle == "Shots fixture")
        #expect(info.bytes > 0)
        #expect(info.path.hasSuffix(".png"))
        #expect(info.path.contains("myCoderScreenshots"))
        // Файл реально на диске.
        #expect(FileManager.default.fileExists(atPath: info.path))
        #expect(try Data(contentsOf: URL(fileURLWithPath: info.path)).count == info.bytes)
        // И он виден в list.
        #expect(ScreenshotsStore.list(homeDirectory: home).contains { $0.path == info.path })
    }

    // MARK: - list

    @Test("list: пустая папка — пусто; seed PNG — метаданные saved")
    func listReadsBack() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(ScreenshotsStore.list(homeDirectory: home).isEmpty)

        let dir = ScreenshotsStore.directory(homeDirectory: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Два PNG + мусорный файл (фильтр по расширению).
        try Data("png-a".utf8).write(to: dir.appendingPathComponent("shot-2026-01-01T00-00-00Z.png"))
        try Data("png-b-longer".utf8).write(to: dir.appendingPathComponent("shot-2026-02-02T00-00-00Z.png"))
        try Data("nope".utf8).write(to: dir.appendingPathComponent("notes.txt"))

        let shots = ScreenshotsStore.list(homeDirectory: home)
        #expect(shots.count == 2, "не-PNG отфильтрован: \(shots.count)")
        // Новые по имени — первыми (сортировка newest-first по имени).
        #expect(shots.first?.path.hasSuffix("shot-2026-02-02T00-00-00Z.png") == true)
        for shot in shots {
            #expect(shot.method == "saved")
            #expect(shot.width == 0 && shot.height == 0)
            #expect(shot.bytes > 0)
            // windowTitle несёт ISO-метку изменения (санитизированную).
            #expect(!shot.windowTitle.contains(":"))
        }
    }

    // MARK: - reveal

    @Test("reveal: каталог создаётся и открывается переданным opener")
    func revealCreatesDirectory() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = ScreenshotsStore.directory(homeDirectory: home)
        #expect(FileManager.default.fileExists(atPath: dir.path) == false)
        var opened: URL?
        ScreenshotsStore.reveal(homeDirectory: home) { opened = $0 }
        #expect(FileManager.default.fileExists(atPath: dir.path) == true)
        #expect(opened?.path == dir.path)
    }
}