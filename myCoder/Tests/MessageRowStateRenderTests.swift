import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер `MessageRow` в богатых состояниях: card одобрения, встроенные
/// изображения, скомпилированный контекст, reasoning и chip'ы маршрута.
///
/// Входы: `NSHostingView` и реальные сообщения с частями всех типов.
/// Выходы: исполненные `body`-цепочки и builder-замыкания в двух темах и
/// двух размерах.
@MainActor
@Suite("Рендер: строка сообщения — состояния", .serialized)
struct MessageRowStateRenderTests {

    private func userMessage(_ content: String) -> Message {
        Message(id: "u1", role: .user, content: content)
    }

    private func assistant(_ configure: (inout Message) -> Void = { _ in }) -> Message {
        var message = Message(id: "a1", role: .assistant, content: "")
        configure(&message)
        return message
    }

    @Test("MessageRow: пользователь и ассистент с текстом")
    func basicRows() {
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: userMessage("Привет, мимо!"), projectRoot: ""))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: assistant { $0.content = "Готово" }, projectRoot: "/tmp"))
    }

    @Test("MessageRow: reasoning, шаги и chip'ы маршрута")
    func reasoningAndRouteRows() {
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: assistant {
                $0.content = "ответ"
                $0.reasoning = "Сначала читаю файлы, потом отвечаю"
            }, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: assistant {
                $0.content = "ответ"
                $0.parts = [.routeInfo(chips: ["openrouter", "free", "high"]), .text("ответ")]
            }, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: assistant {
                $0.parts = [.stepStart, .toolCall(name: "read", args: "{}",
                                                  result: "data", callID: "c1"),
                            .stepFinish]
                $0.isFinished = true
            }, projectRoot: "/tmp"))
    }

    @Test("MessageRow: карточка ожидания одобрения инструмента")
    func approvalRow() throws {
        let approval = PendingToolApproval(
            id: "ap1", callID: "call-1", tool: "bash",
            message: "rm -rf ./build", isDestructive: true)
        let message = assistant { message in
            message.content = ""
            message.parts = [.toolCall(name: "bash", args: "{\"cmd\":\"rm -rf ./build\"}",
                                       result: nil, callID: "call-1")]
            message.pendingApprovalID = approval.id
            message.pendingApprovalTool = approval.tool
            message.pendingApprovalMessage = approval.message
            message.pendingApprovals = [approval]
        }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"), pump: 0.05)
    }

    @Test("MessageRow: встроенные изображения и вложение")
    func imageRows() {
        // Base64 валидного PNG.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let message = assistant { message in
            message.content = "Вот результат"
            message.parts = [.image(base64: png, mimeType: "image/png")]
        }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"), pump: 0.05)

        // Битый base64 → ветка «изображение не декодируется».
        let broken = assistant { message in
            message.parts = [.image(base64: "!!!", mimeType: "image/png")]
        }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: broken, projectRoot: "/tmp"))
    }

    @Test("MessageRow: скомпилированный контекст и сводка")
    func compiledContextRow() {
        let message = assistant { message in
            message.content = "ответ"
            message.parts = [.compiledContext("{\"files\":[\"a.swift\"],\"memory\":[]}")]
            message.contextSummary = "12 файлов, 3 записи памяти"
        }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: message, projectRoot: "/tmp"), pump: 0.05)
    }

    @Test("MessageRow: markdown с кодом и таблицей")
    func markdownRows() {
        let code = assistant { $0.content = """
        Вот пример:

        ```swift
        let x = 42
        print(x)
        ```

        | Файл | Строк |
        | --- | --- |
        | a.swift | 10 |
        """ }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: code, projectRoot: "/tmp"))
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: code, projectRoot: "/tmp"), pump: 0.05)

        // Математика и ссылки — отдельные ветки парсера внутри строки.
        let math = assistant { $0.content = "Формула $E = mc^2$ и [ссылка](/tmp/a.swift)" }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: math, projectRoot: "/tmp"))
    }

    @Test("MessageRow: стримящееся сообщение")
    func streamingRow() {
        let streaming = assistant { message in
            message.content = "Печатаю"
            message.setStreaming(true)
        }
        ViewSmokeHarness.renderStandalone(
            MessageRow(message: streaming, projectRoot: "/tmp"))
    }
}
extension MessageRowStateRenderTests {
    @Test("Потоковый вызов меняет строку при пустом тексте и исчезает после отмены")
    func transientToolProgress() {
        var streaming = assistant { $0.setStreaming(true) }
        let before = streaming
        let call = NativeToolCall(name: "write_file", arguments: #"{"path":"a.md","content":"Hi"#)
        _ = streaming.toolProgress.update(text: "", calls: [call])
        #expect(!MessageRenderEquality.sameRender(before, streaming))
        #expect(streaming.parts.isEmpty)
        #expect(streaming.content.isEmpty)
        ViewSmokeHarness.renderStandalone(MessageRow(message: streaming))
        var truncated = streaming
        _ = truncated.toolProgress.update(text: "", calls: [call], cut: true)
        truncated.setStreaming(false)
        #expect(truncated.toolProgress.cards.first?.truncatedByLimit == true)
        ViewSmokeHarness.renderStandalone(MessageRow(message: truncated))
        streaming.setStreaming(false)
        #expect(streaming.toolProgress.cards.isEmpty)
    }
}
