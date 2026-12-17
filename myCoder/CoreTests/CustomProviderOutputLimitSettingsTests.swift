import Testing
import Foundation
@testable import MyCoderCore

@Suite("Лимит вывода в настройках провайдера (книга, п. 1.1)")
struct CustomProviderOutputLimitSettingsTests {

    private func provider(defaultMax: Int = 0, discovered: [String: Int] = [:]) -> CustomProvider {
        CustomProvider(
            id: "p1", name: "P", type: .openAI, baseURL: "https://example.test/v1",
            models: ["m1"], defaultMaxTokens: defaultMax, discoveredMaxOutputTokens: discovered
        )
    }

    @Test("Новые поля переживают сохранение и чтение")
    func roundTrip() throws {
        let original = provider(defaultMax: 4096, discovered: ["m1": 8192, "m2": 1024])
        let data = try JSONEncoder().encode([original])
        let decoded = try #require(CustomProvider.decodeList(data))
        #expect(decoded.dropped == 0)
        #expect(decoded.providers.first?.defaultMaxTokens == 4096)
        #expect(decoded.providers.first?.discoveredMaxOutputTokens == ["m1": 8192, "m2": 1024])
    }

    @Test("Старый JSON без новых полей читается: лимиты не выдумываются")
    func backwardCompatible() throws {
        let old = """
        [{"id":"p1","name":"P","type":"OpenAI Compatible","baseURL":"https://example.test/v1",
          "apiKey":"","isEnabled":true,"models":["m1"],"supportsTools":true,"acpEnabled":false,
          "requiresAPIKey":true,"customModels":[],"hiddenModels":[]}]
        """
        let decoded = try #require(CustomProvider.decodeList(Data(old.utf8)))
        #expect(decoded.providers.count == 1)
        #expect(decoded.providers.first?.defaultMaxTokens == 0)
        #expect(decoded.providers.first?.discoveredMaxOutputTokens == [:])
    }
}
