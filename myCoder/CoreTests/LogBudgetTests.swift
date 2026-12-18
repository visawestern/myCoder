import Foundation
import Testing
@testable import MyCoderCore

/// Книга улучшений, п. 5.2 (аудит 18.12): общий бюджет на все журналы и их
/// архивы вместо отдельного кольца на каждое семейство. Бюджеты здесь
/// маленькие, папки временные; после каждого шага измеряется сумма размеров
/// всех файлов на диске и проверяется, что свежие строки на месте.
@Suite("LogBudget — общий бюджет журналов и архивов")
struct LogBudgetTests {

    /// Порог ротации одного файла в тестах: кольцо семейства — до 5 × 2 000 байт.
    static let perFileBytes: UInt64 = 2_000

    /// Писатели приложения, которые делят одну папку логов.
    enum Writer: String, CaseIterable, Sendable {
        case appLog, smartSend, scroll, chat, diagnostics

        /// - Input: папка логов. - Output: файл журнала этого писателя.
        /// - What: те же имена и подпапки, что в приложении. - Dependencies: нет.
        func url(in logs: URL) -> URL {
            switch self {
            case .appLog: return logs.appendingPathComponent("api-server.log")
            case .smartSend: return logs.appendingPathComponent("smartsend.log")
            case .scroll: return logs.appendingPathComponent("scroll.log")
            case .chat: return logs.appendingPathComponent("chats/chat-1.log")
            case .diagnostics: return logs.appendingPathComponent("diagnostics/sse.log")
            }
        }

        /// - Input: текст строки, папка логов, бюджет. - Output: нет.
        /// - What: пишет строку тем же путём, что и писатель в приложении.
        /// - Dependencies: `AppLog`, `SmartSendLogFile`, `LogFile`.
        func write(_ text: String, logs: URL, budget: LogBudget) {
            let file = self.url(in: logs)
            switch self {
            case .appLog:
                AppLog.append(text, to: file, maxBytes: LogBudgetTests.perFileBytes, now: Date(), budget: budget)
            case .smartSend:
                SmartSendLogFile.append(text + "\n", to: file, maxBytes: LogBudgetTests.perFileBytes, budget: budget)
            case .scroll, .chat, .diagnostics:
                LogFile.append(text + "\n", to: file, maxBytes: LogBudgetTests.perFileBytes, budget: budget)
            }
        }
    }

    /// - Input: нет. - Output: временный «дом» (папка логов ещё не создана).
    /// - What: у каждого теста своя папка. - Dependencies: FileManager.
    static func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-budget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// - Input: папка. - Output: сумма размеров всех обычных файлов под ней.
    /// - What: независимый от кода бюджета замер диска. - Dependencies: FileManager.
    static func totalBytes(under root: URL) throws -> Int {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return 0 }
        var total = 0
        for path in try manager.subpathsOfDirectory(atPath: root.path) {
            let attributes = try manager.attributesOfItem(atPath: root.appendingPathComponent(path).path)
            if attributes[.type] as? FileAttributeType == .typeRegular {
                total += (attributes[.size] as? NSNumber)?.intValue ?? 0
            }
        }
        return total
    }

    /// - Input: файл. - Output: текст или пустая строка, если файла нет.
    /// - What: чтение для проверок. - Dependencies: Foundation.
    static func text(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// - Input: файл, размер, время изменения. - Output: нет.
    /// - What: создаёт файл нужного размера «из прошлого». - Dependencies: FileManager.
    static func writeFile(_ url: URL, bytes: Int, modified: Date) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x2E, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    @Test("пять журналов пишут одновременно: сумма ≤ бюджета после каждого шага, свежие строки на месте")
    func concurrentFamiliesStayWithinBudget() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        // Пять колец по 10 000 байт вместе дали бы 50 000; бюджет — 12 000.
        let budget = LogBudget(root: logs, maxTotalBytes: 12_000)
        let payload = String(repeating: "x", count: 60)

        for round in 0..<12 {
            await withTaskGroup(of: Void.self) { group in
                for writer in Writer.allCases {
                    group.addTask {
                        for index in 0..<15 {
                            writer.write("\(writer.rawValue)-r\(round)-i\(index) \(payload)", logs: logs, budget: budget)
                        }
                    }
                }
            }
            let total = try Self.totalBytes(under: logs)
            #expect(total <= 12_000, "шаг \(round): \(total) байт")
            for writer in Writer.allCases {
                let current = Self.text(writer.url(in: logs))
                #expect(current.contains("\(writer.rawValue)-r\(round)-i14 "),
                        "шаг \(round): последняя строка \(writer.rawValue) на месте")
            }
        }
        // Кольца семейств целы: архивов старше `.4` не появляется.
        for writer in Writer.allCases {
            #expect(!FileManager.default.fileExists(atPath: writer.url(in: logs).appendingPathExtension("5").path))
        }
    }

    @Test("сначала удаляются самые старые архивы любых семейств, свежие файлы целы")
    func oldestArchivesGoFirst() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        let now = Date()
        let oldestArchive = logs.appendingPathComponent("api-server.log.2")
        let olderArchive = logs.appendingPathComponent("chats/chat-1.log.1")
        let newestArchive = logs.appendingPathComponent("api-server.log.1")
        let api = logs.appendingPathComponent("api-server.log")
        let chat = logs.appendingPathComponent("chats/chat-1.log")
        try Self.writeFile(oldestArchive, bytes: 1_000, modified: now.addingTimeInterval(-400))
        try Self.writeFile(olderArchive, bytes: 1_000, modified: now.addingTimeInterval(-300))
        try Self.writeFile(newestArchive, bytes: 1_000, modified: now.addingTimeInterval(-200))
        try Self.writeFile(api, bytes: 1_000, modified: now.addingTimeInterval(-100))
        try Self.writeFile(chat, bytes: 1_000, modified: now.addingTimeInterval(-50))
        let budget = LogBudget(root: logs, maxTotalBytes: 4_000)

        try LogFile.enforceBudget(budget)

        // 5 000 > 4 000: чистка идёт до нижней отметки 3 600 — уходят два старейших архива.
        let manager = FileManager.default
        #expect(!manager.fileExists(atPath: oldestArchive.path))
        #expect(!manager.fileExists(atPath: olderArchive.path))
        #expect(manager.fileExists(atPath: newestArchive.path))
        #expect(manager.fileExists(atPath: api.path))
        #expect(manager.fileExists(atPath: chat.path))
        #expect(try Self.totalBytes(under: logs) == 3_000)
    }

    @Test("перезапуск: новый процесс на той же папке сразу держит бюджет, свежие строки прошлого запуска целы")
    func restartEnforcesBudget() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        let budget = LogBudget(root: logs, maxTotalBytes: 6_000)
        let api = logs.appendingPathComponent("api-server.log")
        let audit = logs.appendingPathComponent("storage-audit.log")
        let payload = String(repeating: "y", count: 60)

        // Первый запуск: два журнала, кольцо api одно больше бюджета.
        for index in 0..<60 {
            LogFile.append("api-\(index) \(payload)\n", to: api, maxBytes: 1_500, budget: budget)
            if index % 3 == 0 {
                LogFile.append("audit-\(index)\n", to: audit, maxBytes: 1_500, budget: budget)
            }
            #expect(try Self.totalBytes(under: logs) <= 6_000, "первый запуск, строка \(index)")
        }

        // Между запусками старая версия без бюджета оставила давние большие файлы.
        let ancient = Date(timeIntervalSince1970: 1_000_000)
        let legacyArchive = logs.appendingPathComponent("scroll.log.1")
        let legacyChat = logs.appendingPathComponent("chats/old-chat.log")
        try Self.writeFile(legacyArchive, bytes: 9_000, modified: ancient)
        try Self.writeFile(legacyChat, bytes: 8_000, modified: ancient)
        #expect(try Self.totalBytes(under: logs) > 6_000)

        // «Перезапуск»: процесс ничего не помнит, при старте проверяется бюджет.
        LogFile.forgetProcessState(for: budget)
        try LogFile.enforceBudget(budget)
        #expect(try Self.totalBytes(under: logs) <= 6_000)
        #expect(!FileManager.default.fileExists(atPath: legacyArchive.path))
        #expect(!FileManager.default.fileExists(atPath: legacyChat.path))
        #expect(Self.text(api).contains("api-59 "), "свежая строка прошлого запуска доступна")
        #expect(Self.text(audit).contains("audit-57\n"))

        // Ещё один перезапуск без явной проверки: первая же запись пересчитывает папку.
        try Self.writeFile(logs.appendingPathComponent("scroll.log.2"), bytes: 9_000, modified: ancient)
        LogFile.forgetProcessState(for: budget)
        LogFile.append("api-after-restart\n", to: api, maxBytes: 1_500, budget: budget)
        #expect(try Self.totalBytes(under: logs) <= 6_000)
        #expect(Self.text(api).hasSuffix("api-after-restart\n"))
        #expect(Self.text(audit).contains("audit-57\n"))
    }

    @Test("один журнал больше бюджета: остаётся свежий хвост из целых строк")
    func singleOversizedJournalKeepsWholeFreshLines() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        let budget = LogBudget(root: logs, maxTotalBytes: 1_000)
        let url = logs.appendingPathComponent("diagnostics/sse.log")
        // Длина строк разная, поэтому срез хвоста попадает и в середину строки.
        let line: (Int) -> String = { index in
            "line-\(String(String(1_000 + index).dropFirst())) \(String(repeating: "z", count: 30 + index % 7))"
        }

        for index in 0..<80 {
            LogFile.append(line(index) + "\n", to: url, maxBytes: 10_000, budget: budget)
            #expect(try Self.totalBytes(under: logs) <= 1_000, "строка \(index)")
        }

        let lines = Self.text(url).split(separator: "\n").map(String.init)
        #expect(lines.last == line(79))
        let numbers = lines.compactMap { Int($0.dropFirst(5).prefix(3)) }
        #expect(numbers.count == lines.count)
        #expect(zip(lines, numbers).allSatisfy { $0 == line($1) }, "обрывков строк нет")
        #expect(numbers == Array((80 - numbers.count)..<80), "хвост непрерывный")
        #expect(numbers.count > 5)
    }

    @Test("бюджет по умолчанию: вся папка ~/.mycoder/logs, 50 МБ; файлы вне неё не затрагиваются")
    func defaultBudgetCoversAppLogsFolder() {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-budget-home-\(UUID().uuidString)", isDirectory: true)
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        let expected = LogBudget.pathKey(logs)
        let inside = [
            MyCoderPaths.logFile(name: "api-server.log", homeDirectory: home),
            MyCoderPaths.logFile(name: "smartsend.log", homeDirectory: home),
            MyCoderPaths.logFile(name: "scroll.log", homeDirectory: home),
            MyCoderPaths.logFile(name: "storage-audit.log", homeDirectory: home),
            logs.appendingPathComponent("chats/chat-1.log"),
            logs.appendingPathComponent("diagnostics/sse.log.3")
        ]
        for url in inside {
            let budget = LogBudget.enclosing(url)
            #expect(budget.map { LogBudget.pathKey($0.root) } == expected, "\(url.lastPathComponent)")
            #expect(budget?.maxTotalBytes == 50 * 1024 * 1024)
        }
        #expect(LogBudget.enclosing(home.appendingPathComponent("api-server.log")) == nil)
        #expect(LogBudget.enclosing(MyCoderPaths.appDir(homeDirectory: home).appendingPathComponent("mycoder.db")) == nil)
        #expect(LogBudget.appLogs(homeDirectory: home).key == expected)
    }
}
