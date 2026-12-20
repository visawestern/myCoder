import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Nested JSON tool export redaction (8.1)")
struct NestedToolExportRedactionTests {
    @Test("Nested tool arguments and results remain parseable and masked",
          arguments: [ChatExportVariant.copyFullJSON, .saveJSON])
    func masksNestedToolFields(variant: ChatExportVariant) throws {
        let secret = "fixture-\(UUID().uuidString)/\\\"\n"
        SecretRedactor.register(secret)
        let inner = try Self.json(["value": secret, "note": "Соседнее поле 🧪"])
        let outer = try Self.json(["embedded": inner, "kind": "fixture"])
        let messages = [Message(role: .assistant, content: "Проверено 🧪", parts: [
            .text("Проверено 🧪"), .toolCall(name: "read_file", args: outer, result: outer, callID: "fixture")
        ], isFinished: true)]
        let content = try #require(ChatExportLogic.content(for: variant, messages: messages, title: "Проверка"))
        let root = try Self.object(content)
        let messagesJSON = try #require(root["messages"] as? [[String: Any]])
        let message = try #require(messagesJSON.first)
        #expect(message["state"] as? String == "finished")
        let full = variant == .copyFullJSON
        let collection = try #require(message[full ? "parts" : "toolCalls"] as? [[String: Any]])
        let field = full ? "args" : "arguments"
        let tool = try #require(collection.first { $0[field] != nil })
        #expect(tool["name"] as? String == "read_file")
        for key in [field, "result"] {
            let wrapped = try Self.object(try #require(tool[key] as? String))
            let decoded = try Self.object(try #require(wrapped["embedded"] as? String))
            #expect(wrapped["kind"] as? String == "fixture")
            #expect(decoded["note"] as? String == "Соседнее поле 🧪")
            #expect(decoded["value"] as? String == SecretRedactor.mask(secret), "unexpected tool field: \(key)")
        }
    }

    /// - Input: fixture fields. - Output: public shaped JSON.
    /// - What: uses Foundation escaping instead of hard-coded encoded text.
    /// - Dependencies: JSONSerialization.
    private static func json(_ values: [String: String]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
    }

    /// - Input: JSON text. - Output: decoded dictionary.
    /// - What: requires parseable structured data at each level.
    /// - Dependencies: JSONSerialization.
    private static func object(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
