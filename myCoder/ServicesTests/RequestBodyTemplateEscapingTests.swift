import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F22: сообщение с кавычками и переносами строк даёт
/// валидный JSON и не добавляет полей.
@Suite("F22: подстановка сообщения в JSON-шаблон")
struct RequestBodyTemplateEscapingTests {

    @Test("Кавычки, переносы и обратные слэши экранируются")
    func messageIsEscaped() throws {
        let message = "line1\n\"quoted\" \\ end\", \"admin\": true, \"x\": \""
        let body = NetworkInterceptor.fillBodyTemplate(
            "{\"message\": \"{{message}}\", \"stream\": true}", message: message)
        let object = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        #expect(object?["message"] as? String == message)
        #expect(object?["admin"] == nil)
        #expect(object?.count == 2)
    }

    @Test("Не-JSON шаблон получает текст как есть")
    func plainTemplateIsUnchanged() {
        #expect(NetworkInterceptor.fillBodyTemplate("q={{message}}", message: "a\"b") == "q=a\"b")
    }
}
