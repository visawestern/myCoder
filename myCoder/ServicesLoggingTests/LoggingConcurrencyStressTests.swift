import Foundation
import Testing

@testable import MyCoderCore
@testable import MyCoderServicesLogging

/// Книга, п. 4.2, «Как проверить»: 1 000 параллельных операций для
/// `GenerationLogStore` и `ChatConsoleFileSink`. Итог сверяется поштучно:
/// без потерь, дублей и зависаний (прогон под Thread Sanitizer — на Mac).
@Suite("Журналы генерации — 1 000 параллельных записей (книга 4.2)", .timeLimit(.minutes(1)))
struct LoggingConcurrencyStressTests {

    @Test("GenerationLogStore: 1000 записей из параллельных задач — все на месте")
    func generationLogKeepsEveryEntry() async {
        let store = await GenerationLogStore(capacity: 5_000)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1_000 {
                group.addTask {
                    await MainActor.run { store.log(sessionID: "stress", "line-\(index)") }
                }
            }
        }
        let texts = await MainActor.run { store.entries(sessionID: "stress").map(\.text) }
        #expect(texts.count == 1_000)
        #expect(Set(texts) == Set((0..<1_000).map { "line-\($0)" }))
    }

    @Test("ChatConsoleFileSink: 1000 строк из параллельных задач — в файле каждая ровно раз")
    func consoleFileKeepsEveryLine() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("console-stress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = ChatConsoleFileSink(directory: dir, maxBytes: 50_000_000)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1_000 {
                group.addTask { await sink.append(sessionID: "S-1", line: "line-\(index)", date: Date()) }
            }
        }
        await sink.flush()
        let text = try String(contentsOf: dir.appendingPathComponent("S-1.log"), encoding: .utf8)
        let lines = text.split(separator: "\n").compactMap { $0.split(separator: " ").last.map(String.init) }
        #expect(lines.count == 1_000)
        #expect(Set(lines) == Set((0..<1_000).map { "line-\($0)" }))
    }
}
