import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesLogging

@Suite("Provider console diagnostics mask secrets (8.1)")
struct ChatConsoleShortErrorRedactionTests {
    @Test("Decode and mask a nested provider reason without changing its JSON")
    func masksNestedProviderReason() throws {
        let secret = "fixture-\(UUID().uuidString)/\\\"\n"
        SecretRedactor.register(secret)
        let inner = try Self.json(["value": secret, "note": "Проверка 🧪"])
        let nested = try Self.json(["report": inner])
        let body = try Self.json(["error": ["message": nested], "detail": "fallback"])
        let error = DirectChatError.http(status: 422, body: body)
        let display = ChatConsoleLog.shortError(error)
        let prefix = "HTTP 422: "
        #expect(display.hasPrefix(prefix))
        let rendered = String(display.dropFirst(prefix.count))
        let outer = try Self.object(rendered)
        let report = try Self.object(try #require(outer["report"]))
        #expect(report["value"] == SecretRedactor.mask(secret))
        #expect(report["note"] == "Проверка 🧪")
    }

    @Test("Mask a plain response before taking a short preview")
    func masksBeforeTruncatingPlainResponse() {
        let secret = "fixture-\(UUID().uuidString)-late-tail"
        SecretRedactor.register(secret)
        let prefix = String(repeating: "я", count: 144)
        let error = DirectChatError.http(status: 503, body: prefix + secret + " конец")
        let maskedPreview = String((prefix + SecretRedactor.mask(secret) + " конец").prefix(160))
        #expect(ChatConsoleLog.shortError(error) == "HTTP 503: " + maskedPreview)
    }

    @Test("Keep HTTP status but do not scan or preview an oversized body")
    func masksOversizedResponse() {
        let body = String(repeating: "я", count: 256 * 1024 + 1)
        #expect(ChatConsoleLog.shortError(DirectChatError.http(status: 502, body: body))
            == "HTTP 502: …[masked]")
    }

    @Test("Keep the chosen ordinary provider reason and status-only response")
    func preservesOrdinaryReason() throws {
        let body = try Self.json(["error": ["message": "Доступ запрещён 🌿"], "detail": "fallback"])
        #expect(ChatConsoleLog.shortError(DirectChatError.http(status: 403, body: body))
            == "HTTP 403: Доступ запрещён 🌿")
        #expect(ChatConsoleLog.shortError(DirectChatError.http(status: 403, body: ""))
            == "HTTP 403")
    }

    @Test("Direct transport retry masks a complete or cropped value", arguments: [false, true])
    func retryNoticeMasksTransportBeforeCropping(crossesPreview: Bool) {
        let sample = "fixture-token-\(UUID().uuidString)"
        SecretRedactor.register(sample)
        let shownPrefix = "Could not reach the provider: "
        let harmless = "No response from https://fixture.invalid/"
        let edge = 24
        let padding = crossesPreview ? String(repeating: "a", count: 200 - shownPrefix.count - harmless.count - edge) : ""
        let error = DirectChatError.transport(harmless + padding + sample + "/chat/completions")
        let notice = RetryNotice(nextAttempt: 2, maxAttempts: 4, delaySeconds: 3, error: error)
        let text = notice.text
        let leakedInNotice = text.contains(sample) || text.contains(String(sample.prefix(edge)))
        let recorded = ChatConsoleLog.sanitize(text)
        let leakedInConsole = recorded.contains(sample) || recorded.contains(String(sample.prefix(edge)))
        #expect(!leakedInNotice)
        #expect(!leakedInConsole)
        #expect(text.contains("No response from"))
        #expect(notice.nextAttempt == 2)
        #expect(notice.maxAttempts == 4)
        #expect(notice.delaySeconds == 3)
    }

    @Test("Ordinary transport wording is unchanged and oversized reasons are omitted")
    func transportPreviewRemainsBounded() {
        let error = DirectChatError.transport("No response from https://fixture.invalid/v1/chat/completions")
        #expect(ChatConsoleLog.shortError(error) == String(error.localizedDescription.prefix(200)))
        let longer = DirectChatError.transport("Ordinary note: " + String(repeating: "я", count: 210))
        #expect(ChatConsoleLog.shortError(longer) == String(longer.localizedDescription.prefix(200)))
        let oversized = DirectChatError.transport(String(repeating: "я", count: 256 * 1024 + 1))
        #expect(ChatConsoleLog.shortError(oversized) == "…[masked]")
    }

    /// - Input: dictionary fixture. - Output: JSON text.
    /// - What: builds valid JSON with Foundation escaping. - Dependencies: Foundation.
    private static func json(_ values: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
    }

    /// - Input: JSON text. - Output: decoded dictionary.
    /// - What: verifies the nested structure remains usable. - Dependencies: Foundation.
    private static func object(_ value: String) throws -> [String: String] {
        try #require(try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: String])
    }
}
