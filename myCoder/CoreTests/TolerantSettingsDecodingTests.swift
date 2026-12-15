import Foundation
import Testing
@testable import MyCoderCore

/// Audit 2026-12-11, F56: one unreadable field or provider entry no longer
/// resets everything the user saved.
@Suite("Tolerant settings and provider decoding (F56)")
struct TolerantSettingsDecodingTests {

    @Test("неизвестная тема сбрасывает только тему, остальные настройки целы")
    func unknownThemeKeepsOtherFields() throws {
        let json = #"{"theme":"system","language":"Русский","codeFontSize":15,"showLineNumbers":false}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(settings.theme == .dark)
        #expect(settings.language == "Русский")
        #expect(settings.codeFontSize == 15)
        #expect(settings.showLineNumbers == false)
    }

    @Test("нечитаемые настройки сохраняются в резервный ключ")
    func unreadableSettingsAreBackedUp() throws {
        let suite = "tolerant-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let garbage = Data("not json".utf8)
        defaults.set(garbage, forKey: "com.mycoder.settings")

        let settings = AppSettings.load(from: defaults)
        #expect(settings == AppSettings())
        #expect(defaults.data(forKey: AppSettings.unreadableBackupKey) == garbage)
    }

    @Test("одна битая запись провайдера не стирает остальные")
    func badProviderEntryIsDroppedAlone() throws {
        let json = #"""
        [{"id":"a","name":"A","type":"OpenRouter","baseURL":"https://a"},
         {"id":"b","name":"B","type":"No Such Type","baseURL":"https://b"}]
        """#
        let decoded = try #require(CustomProvider.decodeList(Data(json.utf8)))
        #expect(decoded.providers.map(\.id) == ["a"])
        #expect(decoded.dropped == 1)
        #expect(CustomProvider.decodeList(Data("{}".utf8)) == nil)
    }
}
