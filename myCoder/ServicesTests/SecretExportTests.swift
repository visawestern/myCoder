import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesLogging

@Suite("Маскирование до сериализации (8.1)")
struct SecretExportTests {
    @Test("Зарегистрированный секрет отсутствует во всех восьми вариантах экспорта")
    func escapedKey() throws {
        let tail = "sensitiveTail890"
        let key = "a\"\\/\n<&" + tail
        SecretRedactor.register(key)
        let payload = try JSONSerialization.data(withJSONObject: ["detail": key])
        let raw = String(decoding: payload, as: UTF8.self)
        let messages = [
            Message(role: .user, content: "Show " + key),
            Message(role: .assistant, content: key, parts: [
                .text(key), .toolCall(name: "run_command", args: raw, result: key, callID: "call")
            ], reasoning: key, reasoningSegments: [raw])
        ]
        for variant in ChatExportVariant.allCases {
            let text = try #require(ChatExportLogic.content(for: variant, messages: messages, title: key))
            #expect(!text.contains(tail), "secret in \(variant)")
            #expect(text.contains("[masked]"))
            if variant == .copyFullJSON || variant == .saveJSON {
                let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                #expect((json["messages"] as? [Any])?.count == 2)
                #expect((json["title"] as? String)?.contains("[masked]") == true)
            }
        }
        #expect(!ChatExportLogic.fileName(title: key, variant: .saveJSON).contains(tail))
        #expect(!ChatConsoleLog.sanitize(raw).contains(tail))
        let safeJSON = SecretRedactor.redact(raw)
        let decoded = try #require(try JSONSerialization.jsonObject(with: Data(safeJSON.utf8)) as? [String: String])
        #expect(decoded["detail"]?.contains(tail) == false)
    }

    @Test("Формы JSON со слешем и без него не оставляют ключ из пула в логе")
    func poolToLog() throws {
        let domain = "com.mycoder.tests.redaction." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let key = "token\\\"/uniqueSuffixPool934"
        ProviderAPIKeyPoolStore.save(providerID: "sample", pool: [key], defaults: defaults)
        for options: JSONSerialization.WritingOptions in [[], .withoutEscapingSlashes] {
            let json = try JSONSerialization.data(withJSONObject: ["x": key], options: options)
            let line = ChatConsoleLog.sanitize(String(decoding: json, as: UTF8.self))
            #expect(!line.contains("uniqueSuffixPool934"))
            #expect(line.contains("[masked]"))
        }
    }
}
