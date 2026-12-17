import Foundation
import Testing
@testable import MyCoderCore

/// Полный критерий аудита 5.2: все файловые логи ограничены 50 МБ,
/// старые файлы удаляются по кольцу, а сохранённые строки не перемешиваются.
@Suite("LogFile — 10 МБ на файл, максимум 5 файлов")
struct LogFileRotationTests {

    @Test("20 МБ записей: файлов ≤ 5, текущий ≤ 10 МБ, сумма ≤ 50 МБ, порядок строк сохранён")
    func twentyMegabytesStayWithinFiftyMegabytes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")
        let payload = String(repeating: "x", count: 1024 * 1024 - 16)

        for index in 0..<20 {
            let line = String(format: "%08d %@\n", index, payload)
            LogFile.append(line, to: url)
        }

        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])
        #expect(files.count <= 5)
        let sizes = try files.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        #expect(sizes.reduce(0, +) <= 50 * 1024 * 1024)
        let currentSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        #expect(currentSize <= LogFile.maxBytes)

        // Архив .4 старше .3, …, .1; текущий файл — самый новый.
        let ordered = (1...4).reversed().map { url.appendingPathExtension("\($0)") }
            .filter { FileManager.default.fileExists(atPath: $0.path) } + [url]
        var numbers: [Int] = []
        for file in ordered {
            let text = try String(contentsOf: file, encoding: .utf8)
            numbers += text.split(separator: "\n").compactMap {
                Int($0.split(separator: " ", maxSplits: 1).first ?? "")
            }
        }
        #expect(numbers == Array(0..<20))
    }

    @Test("кольцо из четырёх архивов удаляет самый старый файл")
    func ringDropsOldestArchive() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")

        for index in 0...8 {
            LogFile.append("line-\(index)\n", to: url, maxBytes: 8, archiveCount: 4)
        }

        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("4").path))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("5").path))
        let texts = try (1...4).reversed().map {
            try String(contentsOf: url.appendingPathExtension("\($0)"), encoding: .utf8)
        } + [try String(contentsOf: url, encoding: .utf8)]
        #expect(texts.contains { $0.contains("line-0") } == false, "самый старый архив удалён")
        #expect(texts.contains { $0.contains("line-8") })
    }

    @Test("старый лог больше предела подрезается до лимита при первой записи")
    func legacyOversizedLogIsTrimmed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")
        let legacy = Data(repeating: 65, count: 1000)
        try legacy.write(to: url)

        LogFile.append("new\n", to: url, maxBytes: 100, archiveCount: 4)

        let archiveSize = try Data(contentsOf: url.appendingPathExtension("1")).count
        let currentSize = try Data(contentsOf: url).count
        #expect(archiveSize <= 100)
        #expect(currentSize <= 100)
        #expect(try String(contentsOf: url, encoding: .utf8) == "new\n")
    }

    @Test("одна слишком длинная строка не пробивает лимит текущего файла")
    func oversizedLineIsBounded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("api-server.log")

        LogFile.append(String(repeating: "я", count: 100), to: url, maxBytes: 64)

        let data = try Data(contentsOf: url)
        #expect(data.count <= 64)
        #expect(String(decoding: data, as: UTF8.self).contains("…"))
    }

    @Test("уровень info по умолчанию скрывает debug, старый JSON получает info")
    func debugIsOptInAndBackwardCompatible() throws {
        #expect(AppSettings().logLevel == .info)
        #expect(!AppLog.shouldLog(.debug, minimum: .info))
        #expect(AppLog.shouldLog(.debug, minimum: .debug))
        #expect(AppLog.shouldLog(.info, minimum: .info))

        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"theme":"dark"}"#.utf8))
        #expect(old.logLevel == .info)
        var settings = AppSettings()
        settings.logLevel = .debug
        let encoded = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: encoded).logLevel == .debug)
    }
}
