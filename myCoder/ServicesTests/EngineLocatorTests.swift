import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Покрытие `EngineLocator`: verify (рабочий бандл с исполняемым бинарём и
/// Info.plist → версия; бинарник не исполняемый → nil; бинарник без
/// Info.plist → версия пустая, isVerified == false), isVerified, locate
/// (явный путь приоритетнее кандидатов; неверный путь не мешает запасному).
/// Все пути — временные файлы. Тест не читает и не меняет общие настройки.
@Suite("EngineLocator — поиск сборки AntiBrowser", .serialized)
struct EngineLocatorTests {

    /// Собирает фейковый AntiBrowser.app в temp.
    private func makeFakeEngine(executable: Bool = true,
                                withPlist: Bool = true,
                                version: String = "156.0.0") throws -> URL {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-engine-\(UUID().uuidString).app", isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let binary = macos.appendingPathComponent("Chromium")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        if executable {
            // Исполняемый бит: verify проверяет isExecutableFile.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
        }
        if withPlist {
            let plist: [String: Any] = ["CFBundleShortVersionString": version]
            let data = try PropertyListSerialization.data(fromPropertyList: plist,
                                                          format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        }
        return app
    }

    @Test("verify: рабочий бандл — бинарь, версия, isVerified")
    func verifyHappy() throws {
        let app = try makeFakeEngine()
        defer { try? FileManager.default.removeItem(at: app) }

        let info = try #require(EngineLocator.verify(app))
        #expect(info.appURL == app)
        #expect(info.binaryURL.lastPathComponent == "Chromium")
        #expect(info.version == "156.0.0")
        #expect(info.isVerified)
    }

    @Test("verify: бинарник не исполняемый — nil")
    func verifyNonExecutable() throws {
        let app = try makeFakeEngine(executable: false)
        defer { try? FileManager.default.removeItem(at: app) }
        #expect(EngineLocator.verify(app) == nil)
    }

    @Test("verify: бинарник без Info.plist — пустая версия, isVerified false")
    func verifyNoPlist() throws {
        let app = try makeFakeEngine(withPlist: false)
        defer { try? FileManager.default.removeItem(at: app) }

        let info = try #require(EngineLocator.verify(app))
        #expect(info.version.isEmpty)
        #expect(info.isVerified == false)
    }

    @Test("verify: несуществующий путь — nil")
    func verifyMissing() {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-engine-\(UUID().uuidString).app")
        #expect(EngineLocator.verify(app) == nil)
    }

    @Test("locate: настроенный путь приоритетнее запасных, контексты независимы")
    func locateConfigured() throws {
        let app = try makeFakeEngine()
        defer { try? FileManager.default.removeItem(at: app) }
        let defaults = TestDefaults("engine-locate-configured")
        defer { defaults.removeDomain() }
        defaults.set(app.path, forKey: "engine.path")
        #expect(EngineLocator.locate(defaults: defaults)?.appURL == app)
        let other = try makeFakeEngine(version: "157.0.0")
        defer { try? FileManager.default.removeItem(at: other) }

        let first = EngineLocator.locate(configuredPath: app.path, fallbackCandidates: [other])
        let second = EngineLocator.locate(configuredPath: other.path, fallbackCandidates: [app])
        #expect(first?.appURL == app)
        #expect(first?.version == "156.0.0")
        #expect(second?.appURL == other)
        #expect(second?.version == "157.0.0")
    }

    @Test("locate: неверный, пустой или отсутствующий путь не мешает запасному")
    func locateFallthrough() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-engine-\(UUID().uuidString).app")
        let fallback = try makeFakeEngine()
        defer { try? FileManager.default.removeItem(at: fallback) }

        for configuredPath in [missing.path, "", nil] {
            let info = EngineLocator.locate(configuredPath: configuredPath,
                                            fallbackCandidates: [missing, fallback])
            #expect(info?.appURL == fallback)
        }
        #expect(EngineLocator.locate(configuredPath: missing.path, fallbackCandidates: [missing]) == nil)
    }

    @Test("EngineLocatorError: описание упоминает AntiBrowser")
    func errorDescription() {
        #expect(EngineLocatorError.notFound.errorDescription?.contains("AntiBrowser") == true)
    }
}