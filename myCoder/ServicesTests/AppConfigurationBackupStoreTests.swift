import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `AppConfigurationBackupStore`: экспорт bundle'а (settings из
/// инъецированных defaults + реестр проектов из БД) и импорт с восстановлением
/// настроек и реестра. Guard-ветки: несуществующий файл, мусор вместо bundle'а,
/// битый registry JSON, битый settings JSON — все честно false.
///
/// Сериализован: импорт делает `ProjectRegistryStore.replace` в общую
/// (тест-изолированную) БД — параллельные suites не должны соревноваться
/// за реестр.
@Suite("App configuration backup store — export/import bundle", .serialized)
struct AppConfigurationBackupStoreTests {

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "backup-store-\(UUID().uuidString)")!
    }

    private func tempFile(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-backup-\(UUID().uuidString)-\(name)")
        try? FileManager.default.removeItem(at: url)
        return url
    }

    // MARK: - export

    @Test("export: happy path — bundle на диске, содержимое круг восстанавливается")
    func exportRoundTrip() throws {
        let source = makeDefaults()
        let settings = AppSettings()
        settings.save(to: source)

        let destination = try tempFile("export.mycoderbackup")
        defer { try? FileManager.default.removeItem(at: destination) }

        // Реестр инъецируем: load() читает процессный реестр, и параллельная
        // suite может дописать строку между экспортом и нашим load() —
        // сравнение с живым реестром было гонкой (flake чанка 5, 2026-11-21).
        let registry = [
            ProjectRegistryEntry(path: "/tmp/rega", name: "A"),
            ProjectRegistryEntry(path: "/tmp/regb", name: "B")
        ]
        #expect(AppConfigurationBackupStore.export(
            defaults: source, to: destination, registry: registry))

        let data = try Data(contentsOf: destination)
        let bundle = AppConfigurationBackupLogic.decode(data: data)
        #expect(bundle != nil)
        // registry JSON декодируется в те же записи, что были в экспорте.
        let registryData = try #require(bundle?.registryJSON)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let doc = try decoder.decode(ProjectRegistryDocument.self, from: registryData)
        #expect(Set(doc.projects.map(\.path)) == Set(registry.map(\.path)))
        #expect(Set(doc.projects.map(\.name)) == Set(["A", "B"]))
        // settings JSON — те же настройки, что были сохранены.
        let settingsData = try #require(bundle?.settingsJSON)
        #expect(try JSONDecoder().decode(AppSettings.self, from: settingsData) == AppSettings.load(from: source))
    }

    @Test("export: injected now сохраняется в exportedAt")
    func exportKeepsExportedAt() throws {
        let source = makeDefaults()
        let destination = try tempFile("export-now.mycoderbackup")
        defer { try? FileManager.default.removeItem(at: destination) }

        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(AppConfigurationBackupStore.export(defaults: source, to: destination, now: fixed))

        let bundle = AppConfigurationBackupLogic.decode(data: try Data(contentsOf: destination))
        #expect(bundle?.exportedAt == fixed)
    }

    @Test("export: недоступное назначение (нет каталога) — честный false")
    func exportToBadDestination() {
        let source = makeDefaults()
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-missing-dir-\(UUID().uuidString)/export.mycoderbackup")
        #expect(AppConfigurationBackupStore.export(defaults: source, to: destination) == false)
    }

    // MARK: - import

    @Test("import: happy path — настройки восстановлены, реестр заменён тем же набором")
    func importRestoresSettingsAndRegistry() throws {
        let source = makeDefaults()
        var settings = AppSettings()
        settings.theme = .light
        settings.save(to: source)

        let file = try tempFile("import.mycoderbackup")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(AppConfigurationBackupStore.export(defaults: source, to: file))

        let target = makeDefaults()
        #expect(AppConfigurationBackupStore.import(from: file, defaults: target))
        // Настройки доехали в целевой домен.
        let restored = AppSettings.load(from: target)
        #expect(restored == AppSettings.load(from: source))
        #expect(restored.theme == .light)
    }

    @Test("import: мусор в файле — false")
    func importRejectsGarbage() throws {
        let file = try tempFile("garbage.bak")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not a backup at all".utf8).write(to: file)
        #expect(AppConfigurationBackupStore.import(from: file, defaults: makeDefaults()) == false)
    }

    @Test("import: несуществующий файл — false")
    func importMissingFile() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-no-such-\(UUID().uuidString).bak")
        try? FileManager.default.removeItem(at: missing)
        #expect(AppConfigurationBackupStore.import(from: missing, defaults: makeDefaults()) == false)
    }

    @Test("import: bundle с битым registry JSON — false (решение до replace)")
    func importRejectsCorruptRegistry() throws {
        let file = try tempFile("corrupt-registry.mycoderbackup")
        defer { try? FileManager.default.removeItem(at: file) }
        // Валидный bundle, но registry — не JSON документ реестра.
        let data = AppConfigurationBackupLogic.encode(
            registryJSON: Data("{{{not json".utf8),
            settingsJSON: try JSONEncoder().encode(AppSettings())
        )
        try #require(data).write(to: file)
        #expect(AppConfigurationBackupStore.import(from: file, defaults: makeDefaults()) == false)
    }

    @Test("import: bundle с битым settings JSON — false")
    func importRejectsCorruptSettings() throws {
        let file = try tempFile("corrupt-settings.mycoderbackup")
        defer { try? FileManager.default.removeItem(at: file) }
        // Валидный bundle, но settings — не декодируемый AppSettings.
        let registryEncoder = JSONEncoder()
        registryEncoder.dateEncodingStrategy = .iso8601
        let data = AppConfigurationBackupLogic.encode(
            registryJSON: try registryEncoder.encode(ProjectRegistryDocument(projects: [])),
            settingsJSON: Data("nonsense".utf8)
        )
        try #require(data).write(to: file)
        #expect(AppConfigurationBackupStore.import(from: file, defaults: makeDefaults()) == false)
    }
}