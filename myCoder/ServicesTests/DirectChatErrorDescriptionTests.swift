import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Exercise the same localized error text the Direct chat bubble uses.
@Suite("Direct error descriptions mask diagnostic values")
struct DirectChatErrorDescriptionTests {
    @Test("HTTP and provider error detail mask strings inside nested JSON", arguments: [true, false])
    func nestedErrorDetail(isHTTP: Bool) throws {
        let secret = "fixture-\(UUID().uuidString)/\"\\\n"
        SecretRedactor.register(secret)
        let inner = try JSONSerialization.data(withJSONObject: ["detail": secret])
        let body = try JSONSerialization.data(withJSONObject: [
            "details": String(decoding: inner, as: UTF8.self),
            "context": "Контекст 🌿"
        ])
        let bodyText = String(decoding: body, as: UTF8.self)
        let error: DirectChatError = isHTTP ? .http(status: 422, body: bodyText) : .provider(bodyText)
        let prefix = isHTTP ? "Provider returned HTTP 422 — " : "The provider returned an error: "
        let display = error.localizedDescription
        let hasPrefix = display.hasPrefix(prefix)
        #expect(hasPrefix)
        let detailData = Data(display.dropFirst(prefix.count).utf8)
        let displayedBody = try #require(JSONSerialization.jsonObject(with: detailData) as? [String: String])
        let nestedData = Data(try #require(displayedBody["details"]).utf8)
        let displayedInner = try #require(JSONSerialization.jsonObject(with: nestedData) as? [String: String])
        let isMasked = displayedInner["detail"] == SecretRedactor.mask(secret)
        #expect(isMasked)
        #expect(displayedBody["context"] == "Контекст 🌿")
        let originalErrorPreserved: Bool
        switch error {
        case .http(let status, let originalBody):
            originalErrorPreserved = status == 422 && originalBody == bodyText
        case .provider(let originalBody):
            originalErrorPreserved = originalBody == bodyText
        default:
            originalErrorPreserved = false
        }
        #expect(originalErrorPreserved)
    }

    @Test("Redact the entire provider message before taking its 200-character preview")
    func masksBeforeTruncation() {
        let secret = "fixture-\(UUID().uuidString)/discarded-private-tail"
        SecretRedactor.register(secret)
        let ordinary = String(repeating: "ж", count: 183)
        let note = " Конец"
        let error = DirectChatError.provider(ordinary + secret + note)
        let display = error.localizedDescription
        let expected = "The provider returned an error: "
            + String((ordinary + SecretRedactor.mask(secret) + note).prefix(200))
        let matchesPreview = display == expected
        #expect(matchesPreview)
    }

    @Test("Oversized details retain HTTP status but are not partially displayed")
    func masksOversizedDetail() {
        let largeDetail = String(repeating: "ж", count: 256 * 1024 + 1)
        let display = DirectChatError.http(status: 502, body: largeDetail).localizedDescription
        let isMasked = display == "Provider returned HTTP 502 — …[masked]"
        #expect(isMasked)
    }

    @Test("Keep useful context for ordinary provider errors")
    func preservesOrdinaryMessages() {
        #expect(DirectChatError.http(status: 503, body: "").localizedDescription == "Provider returned HTTP 503")
        #expect(DirectChatError.http(status: 403, body: "Доступ запрещён 🌿").localizedDescription
            == "Provider returned HTTP 403 — Доступ запрещён 🌿")
        #expect(DirectChatError.provider("Обычный текст").localizedDescription
            == "The provider returned an error: Обычный текст")
    }
}
