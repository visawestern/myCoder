import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServicesLogging

/// Книга улучшений, п. 5.2 (аудит 18.12): независимые писатели слоя логов —
/// `StorageAuditLog` и файловая консоль чатов `ChatConsoleFileSink` — входят
/// в общий бюджет папки логов. Под давлением уходят старейшие архивы шумной
/// консоли, а не история аудита; после перезапуска хвост чата доступен.
@Suite("LogBudget — аудит и консоль чатов в одном бюджете")
struct LogBudgetFamiliesTests {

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

    @Test("аудит и консоль пишут параллельно: сумма ≤ бюджета, аудит цел, хвост чата переживает перезапуск")
    func auditAndChatShareBudget() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-budget-families-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = MyCoderPaths.logsDir(homeDirectory: home)
        let chats = logs.appendingPathComponent("chats", isDirectory: true)
        let auditURL = StorageAuditLog.logURL(homeDirectory: home)
        let chatURL = chats.appendingPathComponent("chat-1.log")
        // Кольцо консоли — до 5 × 1 000 байт, аудит растёт без ротации; бюджет 4 000.
        let budget = LogBudget(root: logs, maxTotalBytes: 4_000)
        let sink = ChatConsoleFileSink(directory: chats, maxBytes: 1_000, archiveCount: 4, budget: budget)
        let payload = String(repeating: "c", count: 40)

        for round in 0..<10 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for index in 0..<4 {
                        try StorageAuditLog.append(action: "create", detail: "project-r\(round)-i\(index)",
                                                   homeDirectory: home, budget: budget)
                    }
                }
                group.addTask {
                    for index in 0..<10 {
                        await sink.append(sessionID: "chat-1", line: "chat-r\(round)-i\(index) \(payload)", date: Date())
                    }
                }
                try await group.waitForAll()
            }
            let total = try Self.totalBytes(under: logs)
            #expect(total <= 4_000, "шаг \(round): \(total) байт")
            let audit = try String(contentsOf: auditURL, encoding: .utf8)
            #expect(audit.split(separator: "\n").count == 4 * (round + 1), "история аудита не тронута")
            let chat = try String(contentsOf: chatURL, encoding: .utf8)
            #expect(chat.contains("chat-r\(round)-i9 "), "свежая строка консоли на месте")
        }

        // «Перезапуск»: процесс ничего не помнит, приёмник консоли новый.
        LogFile.forgetProcessState(for: budget)
        let nextRun = ChatConsoleFileSink(directory: chats, maxBytes: 1_000, archiveCount: 4, budget: budget)
        let previous = try await nextRun.previousRunLines(sessionID: "chat-1", maxLines: 3)
        #expect(previous.lines.last?.contains("chat-r9-i9 ") == true, "хвост прошлого запуска доступен")

        await nextRun.append(sessionID: "chat-1", line: "chat-after-restart", date: Date())
        try StorageAuditLog.append(action: "restore", detail: "after-restart", homeDirectory: home, budget: budget)
        #expect(try Self.totalBytes(under: logs) <= 4_000)
        #expect(try String(contentsOf: chatURL, encoding: .utf8).contains("chat-after-restart"))
        let audit = try String(contentsOf: auditURL, encoding: .utf8)
        #expect(audit.split(separator: "\n").count == 41)
    }
}
