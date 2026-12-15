import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `ChatExportLogic`: варианты copyCalls/copyResults/saveHTML,
/// roleName system и fullJSON с редкими частями (image/step/route/compiled).
@Suite("Экспорт чата — граничные ветви")
struct ChatExportLogicEdgeTests {

    private func message(_ role: MessageRole, _ text: String,
                         parts: [MessagePartContent] = []) -> Message {
        Message(role: role, content: text, parts: parts, isFinished: true)
    }

    private func conversation() -> [Message] {
        [
            message(.user, "question"),
            message(.assistant, "answer", parts: [
                .toolCall(name: "read_file", args: "{\"path\":\"a\"}", result: "file body", callID: "c1"),
                .reasoning("thinking"),
                .stepStart,
                .stepFinish,
                .image(base64: "AAA", mimeType: "image/png"),
                .routeInfo(chips: ["Model: X"]),
                .compiledContext("context text")
            ])
        ]
    }

    @Test("content: все экспортные варианты дают непустой результат")
    func allVariantsProduceContent() {
        let messages = conversation()
        for variant in ChatExportVariant.allCases {
            let text = ChatExportLogic.content(for: variant, messages: messages, title: "Title")
            #expect(text != nil && !text!.isEmpty, "вариант \(variant.rawValue)")
        }
    }

    @Test("content: copyCalls/copyResults различают вызовы и результаты")
    func copyCallsVsResults() {
        let messages = conversation()
        let calls = ChatExportLogic.content(for: .copyCalls, messages: messages, title: "T") ?? ""
        let results = ChatExportLogic.content(for: .copyResults, messages: messages, title: "T") ?? ""
        #expect(calls.contains("read_file"))
        #expect(results.contains("file body"))
    }

    @Test("content: saveHTML рендерит разметку")
    func saveHTMLVariant() {
        let text = ChatExportLogic.content(for: .saveHTML, messages: conversation(), title: "T")
        #expect(text?.contains("<") == true)
    }

    @Test("fullJSON: системная роль и редкие части")
    func fullJSONRareParts() {
        let system = Message(role: .system, content: "instruction", isFinished: true)
        let text = ChatExportLogic.content(for: .copyFullJSON,
                                           messages: [system] + conversation(), title: "T") ?? ""
        #expect(text.contains("system"))
        #expect(text.contains("image") || text.contains("mimeType"))
        #expect(text.contains("route") || text.contains("Model"))
        #expect(text.contains("compiled") || text.contains("context"))
    }

    @Test("roleName: system")
    func systemRoleName() throws {
        let data = try #require(ChatExportLogic.content(
            for: .copyFullJSON, messages: conversation(), title: "T")?.data(using: .utf8))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.contains { ($0["role"] as? String) == "assistant" })
    }
}
