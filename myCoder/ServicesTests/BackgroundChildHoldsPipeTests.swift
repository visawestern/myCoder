import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F17: команда, оставившая фоновый процесс с открытым
/// stdout (`server &`), должна завершиться сразу, а не ждать EOF пайпа.
@Suite("F17: фоновый потомок держит пайп")
struct BackgroundChildHoldsPipeTests {

    @Test("Команда с `sleep 30 &` завершается и отдаёт свой вывод")
    func childHoldingPipeDoesNotHangCompletion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bg-child-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        let id = await center.start(
            command: "sleep 30 & echo started", workingDirectory: root.path,
            sessionID: "chat-f17", timeoutSeconds: 20)
        // До исправления обработчик завершения ждал EOF 30 с, и ограниченное
        // ожидание возвращало nil.
        let finished = await center.awaitCompletion(id: id, timeoutSeconds: 10)
        #expect(finished?.state == .completed)
        #expect(finished?.output.contains("started") == true)
    }
}
