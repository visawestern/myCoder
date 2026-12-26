import Testing
import MyCoderCore
import MyCoderUI

@Suite("Passive send metadata footer labels")
struct MessageSendInfoFooterLocalizationTests {
    @Test("Explicit app language localizes footer labels without changing recorded ID bytes")
    func localizedLabelsAndLiteralIDs() {
        let expected: [(AppLanguage, String, String, String, String)] = [
            (.english, "Provider", "Model", "Params", "Parameters"),
            (.russian, "Провайдер", "Модель", "Параметры", "Параметры"),
            (.spanish, "Proveedor", "Modelo", "Parámetros", "Parámetros"),
            (.french, "Fournisseur", "Modèle", "Paramètres", "Paramètres"),
            (.german, "Anbieter", "Modell", "Parameter", "Parameter"),
            (.chineseSimplified, "提供商", "模型", "参数", "参数"),
            (.japanese, "プロバイダー", "モデル", "パラメータ", "パラメーター"),
            (.korean, "공급자", "모델", "매개변수", "매개변수"),
            (.portuguese, "Provedor", "Modelo", "Parâmetros", "Parâmetros"),
            (.arabic, "الموفر", "النموذج", "المعلمات", "المعلمات")
        ]
        #expect(expected.map { $0.0 } == AppLanguage.allCases)
        // Deliberately distinct literal ID spellings with whitespace and Unicode.
        let provider = " fixture/Рrovider:% "
        let model = "fixture/model-e\u{0301}:β "
        for (language, providerTitle, modelTitle, shortTitle, fullTitle) in expected {
            let providerHelp = MessageSendInfoFooterLocalization.providerTooltip(provider, language: language)
            let modelHelp = MessageSendInfoFooterLocalization.modelTooltip(model, language: language)
            #expect(providerHelp.utf8.elementsEqual((providerTitle + ": " + provider).utf8))
            #expect(modelHelp.utf8.elementsEqual((modelTitle + ": " + model).utf8))
            let parameters = MessageSendInfoFooterLocalization.parameterChip(language: language)
            #expect(parameters.label == shortTitle)
            #expect(parameters.tooltip == fullTitle)
        }
    }
}
