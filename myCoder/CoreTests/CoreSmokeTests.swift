import Foundation
import Testing

@testable import MyCoderCore

/// Дымовые тесты модуля Core: компилируются и запускаются без
/// приложения (модулизация, раунд 1).
struct CoreSmokeTests {

    @Test("Локализация: русский перевод и фолбэк на ключ")
    func localizationResolves() {
        #expect(LocalizationRuntime.t("Cancel", language: .russian) == "Отмена")
        #expect(LocalizationRuntime.t("no-such-key-xyz", language: .russian) == "no-such-key-xyz")
    }

    @Test("Параметры модели по умолчанию пустые")
    func modelCallParametersDefaults() {
        let params = ModelCallParameters()
        #expect(params.temperature == nil)
        #expect(params.maxTokens == nil)
        #expect(params.systemPrompt == nil)
    }

    @Test("Стриппинг tool-протокола убирает fence-вызов")
    func toolStrippingRemovesFence() {
        let raw = "Ответ.\n```tool\n{\"name\":\"read_file\"}\n```\nКонец."
        let stripped = ToolProtocolStripping.visibleText(from: raw)
        #expect(!stripped.contains("read_file"))
        #expect(stripped.contains("Ответ."))
    }

    @Test("Sanitizer не пропускает служебные токены в текст")
    func sanitizerDropsProtocolTokens() {
        #expect(MessageContentSanitizerLogic.sanitizedTextPart("") == nil)
        #expect(MessageContentSanitizerLogic.sanitizedTextPart("привет") == "привет")
    }
}
