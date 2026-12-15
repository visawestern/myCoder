import Foundation
import Testing
@testable import MyCoderCore
import MyCoderTestSupport

/// P6 (ревью 2026-12-13): автоматическая отправка (HTTP API, запуск цели,
/// промпт узла спеки) во время сборки контекста прошлой отправки молча
/// пропадала: `sendMessage` отказывал, а черновик пользователя возвращался в
/// поле поверх автоматического текста. Теперь текст встаёт в очередь чата.
@Suite("Автоотправка во время сборки контекста")
struct AutomaticSendQueueTests {
    @Test("Пока собирается контекст, автоматический текст уходит в очередь")
    func queuedWhileCompiling() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Notifications.swift")
        let body = source.components(separatedBy: "func sendAutomatically(_ text: String) {").dropFirst().first ?? ""
        let guardRange = body.range(of: "if appState.isCompilingContext {")
        let enqueueRange = body.range(of: "messageQueue.enqueue(")
        let sendRange = body.range(of: "sendMessage()")
        #expect(guardRange != nil && enqueueRange != nil && sendRange != nil)
        if let guardRange, let enqueueRange, let sendRange {
            #expect(guardRange.lowerBound < enqueueRange.lowerBound)
            #expect(enqueueRange.lowerBound < sendRange.lowerBound,
                    "проверка сборки контекста должна стоять до отправки")
        }
    }
}
