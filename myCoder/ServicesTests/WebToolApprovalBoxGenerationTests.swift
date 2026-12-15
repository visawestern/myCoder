import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// R8 (2026-12-09): поколения ответов в approval-боксе.
///
/// Поздний ответ пользователя после таймаута оставлял сигнал семафора;
/// следующее ожидание просыпалось мгновенно и получало ложный nil.
@Suite("WebToolApprovalBox — поколения ответов")
struct WebToolApprovalBoxGenerationTests {

    @Test("поздний ответ прошлого поколения не будит новое ожидание")
    func staleSignalDoesNotWakeNextGeneration() async {
        let box = WebToolApprovalBox()
        let first = WebToolApprovalRequest(id: "a", tool: "read_file", message: "m")
        box.post(first)
        // Ожидание истекло, сигнала нет.
        #expect(box.awaitAnswer(timeoutSeconds: 0) == nil)
        // Пользователь отвечает ПОСЛЕ таймаута → остаётся сигнал семафора.
        box.resolve(id: "a", approved: true)

        let second = WebToolApprovalRequest(id: "b", tool: "read_file", message: "m")
        box.post(second)
        let start = Date()
        // Остаточный сигнал не должен дать мгновенный ложный вердикт:
        // честный таймаут нового поколения.
        #expect(box.awaitAnswer(timeoutSeconds: 1) == nil)
        #expect(Date().timeIntervalSince(start) >= 0.9,
                "остаточный сигнал разбудил новое ожидание досрочно")
    }

    @Test("ответ текущего поколения возвращается сразу")
    func currentGenerationAnswerIsDelivered() async {
        let box = WebToolApprovalBox()
        box.post(WebToolApprovalRequest(id: "x", tool: "read_file", message: "m"))
        let waiter = Task { box.awaitAnswer(timeoutSeconds: 5) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        box.resolve(id: "x", approved: false)
        #expect(await waiter.value == false)
    }
}
