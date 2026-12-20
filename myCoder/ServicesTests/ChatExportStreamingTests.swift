import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 7.5: экспорт посреди стрима — валидный JSON с явным
/// `state`, а недописанный ```tool блок вынесен в `partialToolCall`;
/// законченный ход экспортируется как раньше плюс `state: finished`.
@Suite("Экспорт чата: состояние идущего хода")
struct ChatExportStreamingTests {

    private let openBlock = "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"a.html\", \"content\": \"<h1>"

    private func streamingChat() -> [Message] {
        [
            Message(role: .user, content: "Сделай страницу", isFinished: true),
            Message(role: .assistant,
                    content: "Пишу файл.\n\n" + openBlock,
                    isStreaming: true,
                    parts: [.text("Пишу файл.\n\n" + openBlock)])
        ]
    }

    private func finishedChat() -> [Message] {
        let closed = "Готово.\n```tool\n{\"name\": \"read_file\"}\n```\nКонец."
        return [
            Message(role: .user, content: "Сделай страницу", isFinished: true),
            Message(role: .assistant, content: closed,
                    parts: [.text(closed),
                            .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1")],
                    isFinished: true)
        ]
    }

    /// - Input: вариант экспорта и сообщения. - Output: массив сообщений JSON.
    /// - What: экспорт и строгий разбор JSON. - Dependencies: `ChatExportLogic`.
    private func exportedMessages(_ variant: ChatExportVariant, _ messages: [Message]) throws -> [[String: Any]] {
        let raw = try #require(ChatExportLogic.content(
            for: variant, messages: messages, title: "T", exportedAt: Date(timeIntervalSince1970: 0)))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        return try #require(root["messages"] as? [[String: Any]])
    }

    @Test("полный JSON во время стрима: state streaming, блок вынесен в partialToolCall")
    func fullJSONDuringStreaming() throws {
        let messages = try exportedMessages(.copyFullJSON, streamingChat())
        #expect(messages[0]["state"] as? String == "finished")
        let assistant = messages[1]
        #expect(assistant["state"] as? String == "streaming")
        #expect(assistant["content"] as? String == "Пишу файл.")
        #expect(assistant["partialToolCall"] as? String == openBlock)
        let parts = try #require(assistant["parts"] as? [[String: Any]])
        let texts = parts.compactMap { $0["text"] as? String }
        #expect(texts == ["Пишу файл."])
        #expect(!texts.joined().contains("```tool"))
    }

    @Test("компактный JSON во время стрима: state и partialToolCall, текст без сырого блока")
    func compactJSONDuringStreaming() throws {
        let messages = try exportedMessages(.saveJSON, streamingChat())
        let assistant = try #require(messages.last)
        #expect(assistant["state"] as? String == "streaming")
        #expect(assistant["partialToolCall"] as? String == openBlock)
        #expect((assistant["text"] as? String)?.contains("```tool") == false)
        #expect(messages.first?["state"] as? String == "finished")
    }

    @Test("ход только с недописанным вызовом не пропадает из экспорта")
    func onlyPartialCallIsExported() throws {
        let chat = [Message(role: .assistant, content: openBlock, isStreaming: true, parts: [.text(openBlock)])]
        let messages = try exportedMessages(.saveJSON, chat)
        #expect(messages.count == 1)
        #expect(messages[0]["partialToolCall"] as? String == openBlock)
        let full = try exportedMessages(.copyFullJSON, chat)
        #expect((full[0]["parts"] as? [[String: Any]])?.isEmpty == true, "пустая часть убрана")
    }

    @Test("законченный ход: всё как раньше, только добавлен state finished")
    func finishedExportUnchanged() throws {
        let chat = finishedChat()
        let full = try exportedMessages(.copyFullJSON, chat)
        let assistant = full[1]
        #expect(assistant["state"] as? String == "finished")
        #expect(assistant["content"] as? String == chat[1].content)
        #expect(assistant["partialToolCall"] == nil)
        #expect(assistant["isFinished"] as? Bool == true)
        #expect(Set(assistant.keys) == [
            "id", "role", "content", "timestamp", "isFinished", "state",
            "reasoning", "reasoningSegments", "parts"
        ])
        let parts = try #require(assistant["parts"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == chat[1].content)
        #expect(parts.count == 2)

        let compact = try exportedMessages(.saveJSON, chat)
        #expect(Set(compact[1].keys) == ["role", "text", "state", "toolCalls"])
        #expect(compact[1]["state"] as? String == "finished")
    }

    @Test("законченный, но оборванный посреди блока ответ — interrupted, блок вынесен")
    func finishedCutAnswerIsInterrupted() {
        let message = Message(role: .assistant, content: "x\n" + openBlock, isFinished: true)
        let split = ChatExportStreamingLogic.split(message)
        #expect(ChatExportStreamingLogic.state(of: message) == "interrupted")
        #expect(split.content == "x")
        #expect(split.partialToolCall == openBlock)
    }

    @Test("ход на паузе (не стрим, но не закончен) — тоже streaming")
    func pausedTurnIsInProgress() {
        let paused = Message(role: .assistant, content: "?", isStreaming: false, isFinished: false)
        #expect(ChatExportStreamingLogic.state(of: paused) == "streaming")
        let user = Message(role: .user, content: "привет")
        #expect(ChatExportStreamingLogic.state(of: user) == "finished")
    }

    @Test("закрытый блок и ```tool_result не выносятся")
    func closedAndResultFencesStay() {
        let closed = "a\n```tool\n{}\n```\nb"
        #expect(ChatExportStreamingLogic.splitPartialToolCall(closed).partial == nil)
        let result = "a\n```tool_result\n{\"ok\": true"
        #expect(ChatExportStreamingLogic.splitPartialToolCall(result).partial == nil)
        let open = ChatExportStreamingLogic.splitPartialToolCall("a\n```tool\n{\"name\"")
        #expect(open.text == "a")
        #expect(open.partial == "```tool\n{\"name\"")
    }
}
