import AppKit
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `ScreenshotsStore`: единый путь «скриншот своего окна → папка
/// `~/myCoderScreenshots`» — captureAndSave (успех с настоящим окном-фикстурой
/// + честный `captureFailed` в headless), list (пусто/seed PNG/сортировка
/// newest-first/фильтр не-PNG/metadata из resourceValues), reveal, directory,
/// ShotInfo.dictionary + Error.localizedDescription.
@MainActor
@Suite("ScreenshotsStore — скриншоты окна в папку")
struct ScreenshotsStoreTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-shots-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Only the explicitly opted-in physical-window check may show this fixture.
    private func makeFrontWindow() throws -> NSWindow {
        try #require(ProcessInfo.processInfo.environment["MYCODER_QA_VISIBLE_CAPTURE_WINDOW"] == "1")
        _ = NSApplication.shared // иначе NSApp == nil и frontWindow молчит
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 260),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        window.title = "Shots fixture"
        window.contentView = WindowCaptureTestFixture.PaintedView(
            frame: NSRect(x: 0, y: 0, width: 360, height: 260))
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

    @Test("captureAndSave: explicitly absent target fails without writing")
    func captureFailsHeadless() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        do {
            _ = try ScreenshotsStore.captureAndSave(homeDirectory: home, capture: {
                AppWindowCapture.captureResolvedWindow(nil)
            })
            Issue.record("A nil resolved target must never capture another window")
        } catch let error as ScreenshotsStore.Error {
            #expect(error == .captureFailed)
        }
        #expect(!FileManager.default.fileExists(atPath: ScreenshotsStore.directory(homeDirectory: home).path))
    }

    @Test("captureAndSave: real unordered window renders and persists exact PNG")
    func captureSavesRealWindow() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let window = try WindowCaptureTestFixture.make(width: 360, height: 260, title: "Shots fixture")
        defer { WindowCaptureTestFixture.close(window) }
        var captured: AppWindowCapture.Shot?
        let info = try ScreenshotsStore.captureAndSave(homeDirectory: home, capture: {
            let shot = AppWindowCapture.captureResolvedWindow(window)
            captured = shot
            return shot
        })
        let shot = try #require(captured)
        try WindowCaptureTestFixture.requireUnordered(window)
        try requireSavedShot(info, home: home, expectedPNG: shot.pngData)
    }

    /// Foreground selection and the default capture entry are a separate,
    /// opt-in native check; this must not run during an autonomous full suite.
    @Test("Opt-in visible focused window is captured through the default entry",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_VISIBLE_CAPTURE_WINDOW"] == "1"))
    func captureSavesFocusedVisibleWindow() throws {
        try #require(TestRunDetector.isRunningTests)
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let window = try makeFrontWindow()
        defer { WindowCaptureTestFixture.close(window) }
        try #require(window.isVisible && window.isKeyWindow && AppWindowCapture.frontWindow() === window,
                     "The actual fixture must be front/key; do not infer focus")
        try #require(AppWindowCapture.captureProvider == nil)
        let info = try ScreenshotsStore.captureAndSave(homeDirectory: home)
        try requireSavedShot(info, home: home, expectedPNG: nil)
    }

    private func requireSavedShot(_ info: ScreenshotsStore.ShotInfo, home: URL, expectedPNG: Data?) throws {
        #expect(["cacheDisplay", "layerRender", "pdf"].contains(info.method))
        #expect(info.width >= 360)
        #expect(info.height >= 260)
        #expect(info.windowTitle == "Shots fixture")
        #expect(info.bytes > 0)
        #expect(info.path.hasSuffix(".png"))
        let file = URL(fileURLWithPath: info.path).resolvingSymlinksInPath()
        let folder = ScreenshotsStore.directory(homeDirectory: home).resolvingSymlinksInPath()
        #expect(file.deletingLastPathComponent().path == folder.path)
        let onDisk = try Data(contentsOf: file)
        #expect(onDisk.count == info.bytes)
        if let expectedPNG { #expect(onDisk == expectedPNG) }
        try WindowCaptureTestFixture.requireTwoColorPNG(onDisk, atLeast: 360, height: 260)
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