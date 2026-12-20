import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Provider health diagnostic preview masks values (8.1)")
struct ProviderHealthRedactionTests {
    @Test("Transport diagnostics are masked only for display")
    func nestedTransportReasonIsMaskedInTooltip() throws {
        let secret = "fixture-\(UUID().uuidString)/\\\"\n"
        SecretRedactor.register(secret)
        let inner = try JSONSerialization.data(withJSONObject: ["value": secret])
        let raw = try JSONSerialization.data(withJSONObject: [
            "detail": String(decoding: inner, as: UTF8.self),
            "context": "Подсказка 🌿"
        ])
        let reason = String(decoding: raw, as: UTF8.self)
        let state = ProviderHealthLogic.classify(error: DirectChatError.transport(reason))
        #expect(state == .unavailable(reason: reason))
        #expect(ProviderHealthLogic.level(for: state) == .error)
        let label = ProviderHealthLogic.label(for: state)
        #expect(label.contains(SecretRedactor.mask(secret)))
        #expect(label.contains("Подсказка 🌿"))
    }

    @Test("Provider previews mask before the existing 80-character cut")
    func masksProviderReasonBeforeCutting() {
        let secret = "fixture-\(UUID().uuidString)-private-tail"
        SecretRedactor.register(secret)
        let ordinary = String(repeating: "я", count: 65)
        let state = ProviderHealthLogic.classify(error: DirectChatError.provider(ordinary + secret + "!"))
        let preview = String((ordinary + SecretRedactor.mask(secret) + "!").prefix(80))
        #expect(ProviderHealthLogic.level(for: state) == .error)
        #expect(ProviderHealthLogic.label(for: state) == L.t("unavailable: %@", preview))
    }

    @Test("Tooltip is bounded and oversized diagnostic content is not inspected")
    func boundsTooltipDetails() {
        let ordinary = String(repeating: "я", count: 205)
        let long = ProviderHealthState.unavailable(reason: ordinary)
        #expect(ProviderHealthLogic.label(for: long) == L.t("unavailable: %@", String(ordinary.prefix(200))))
        let oversized = ProviderHealthState.unavailable(reason: String(repeating: "я", count: 256 * 1024 + 1))
        #expect(ProviderHealthLogic.label(for: oversized) == L.t("unavailable: %@", "…[masked]"))
    }

    @Test("Ordinary reason and transport-independent health captions are preserved")
    func preservesOrdinaryCaptions() {
        let ordinary = "Временная ошибка 🌿"
        let unavailable = ProviderHealthLogic.classify(error: DirectChatError.provider(ordinary))
        #expect(ProviderHealthLogic.label(for: unavailable) == L.t("unavailable: %@", ordinary))
        let http = ProviderHealthLogic.classify(error: DirectChatError.http(status: 503, body: ordinary))
        #expect(ProviderHealthLogic.label(for: http) == L.t("unavailable: %@", "HTTP 503"))
        #expect(ProviderHealthLogic.label(for: .keyRejected) == L.t("API key rejected"))
        #expect(ProviderHealthLogic.label(for: .ok) == L.t("working"))
    }
}
