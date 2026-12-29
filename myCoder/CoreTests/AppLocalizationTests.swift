import Foundation
import Testing
@testable import MyCoderCore

@MainActor
@Suite("App localization")
struct AppLocalizationTests {

    @Test("English and Russian differ for settings title")
    func localizedSettingsTitle() {
        let en = AppLocalization.string(.settingsGeneralTitle, language: .english)
        let ru = AppLocalization.string(.settingsGeneralTitle, language: .russian)
        #expect(en == "General")
        #expect(ru == "Общие")
        #expect(en != ru)
    }

    @Test("Prompt placeholder switches with language")
    func localizedPrompt() {
        let en = MiMoCopy.promptPlaceholder(language: .english)
        let ru = MiMoCopy.promptPlaceholder(language: .russian)
        #expect(en.contains("Ask myCoder"))
        #expect(ru.contains("Спросите"))
    }

    @Test("Parses stored language")
    func parsesLanguage() {
        #expect(AppLanguage.from(stored: "Russian") == .russian)
        #expect(AppLanguage.from(stored: "unknown") == .english)
    }

    @Test("Every key has a translation entry for all 10 languages")
    func everyKeyHasAllLanguages() {
        let languageKeys = ["en", "ru", "es", "fr", "de", "zh", "ja", "ko", "pt", "ar"]
        let gaps: [String] = AppLocalizationKey.allCases.compactMap { key in
            guard let entry = AppLocalization.translations[key.rawValue] else {
                return "\(key.rawValue) has no dict entry"
            }
            let missing = languageKeys.filter { entry[$0] == nil || entry[$0]!.isEmpty }
            return missing.isEmpty ? nil : "\(key.rawValue) missing: \(missing)"
        }
        #expect(gaps.isEmpty, "Translation gaps: \(gaps)")
    }

    @Test("Every translation uses only valid language keys")
    func onlyValidLanguageKeys() {
        let valid = Set(["en", "ru", "es", "fr", "de", "zh", "ja", "ko", "pt", "ar"])
        let invalid = AppLocalization.translations.values.flatMap { Array($0.keys) }.filter { !valid.contains($0) }
        #expect(invalid.isEmpty, "Invalid language keys: \(invalid)")
    }

    @Test("Every string-table entry has all 10 languages")
    func everyTableEntryHasAllLanguages() {
        let languageKeys = ["en", "ru", "es", "fr", "de", "zh", "ja", "ko", "pt", "ar"]
        let gaps: [String] = AppLocalization.translations.compactMap { key, entry in
            let missing = languageKeys.filter { entry[$0]?.isEmpty != false }
            return missing.isEmpty ? nil : "\(key) missing: \(missing)"
        }
        #expect(gaps.isEmpty, "Translation gaps: \(gaps)")
    }

    @Test("Translation parts do not overlap")
    func translationPartsDoNotOverlap() {
        let parts = [
            Set(AppLocalization.translationsPart1().keys),
            Set(AppLocalization.translationsPart2().keys),
            Set(AppLocalization.translationsPart3().keys),
        ]
        for i in parts.indices {
            for j in parts.indices where j > i {
                let overlap = parts[i].intersection(parts[j])
                #expect(overlap.isEmpty, "Parts \(i + 1) and \(j + 1) overlap: \(overlap.sorted())")
            }
        }
    }

    @Test("Late hardcoded strings are translated")
    func lateHardcodedStringsTranslated() {
        for key in ["Chat title", "Save title", "Delete this chat?", "Open", "Export", "Import",
                    "Language Servers (LSP)", "Routing mode", "Rollback complete"] {
            for language in AppLanguage.allCases {
                let value = AppLocalization.string(forEnglish: key, language: language)
                #expect(value != key || language == .english,
                        "\(key) is not translated for \(language)")
            }
        }
    }

    @Test("STRATA subtitle is translated without changing the brand or protocol names")
    func strataSubtitle() throws {
        let brand = LocalProviderKind.strata.displayName
        let key = AppLocalizationKey.locLocalStrataHTTPAPI
        let english = AppLocalization.string(key, language: .english)
        for language in AppLanguage.allCases {
            let template = AppLocalization.string(key, language: language)
            #expect(template != english || language == .english)
            try #require(template.filter { $0 == "%" }.count == 1 && template.contains("%@"))
            let title = String(format: template, brand)
            if language == .english {
                #expect(title == "STRATA · OpenAI-compatible HTTP API")
            }
            #expect([brand, "OpenAI", "HTTP", "API"].allSatisfy { title.contains($0) })
        }
    }

    @Test("Заголовок instant-grep получает перевод без пометки Beta")
    func instantGrepLabelNeverAdvertisesBeta() throws {
        let key = AppLocalizationKey.locIndexRepositoriesForInstantGrep.rawValue
        for language in AppLanguage.allCases {
            let languageCode = try #require(language.localeIdentifier.split(separator: "_").first)
            let translated = try #require(AppLocalization.translations[key]?[String(languageCode)])
            let visible = LocalizationRuntime.t(key, language: language)
            #expect(visible == translated, "Использован не перевод для \(language)")
            #expect(!visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(visible != key)
            for marker in ["Beta", "ベータ", "베타", "بيتا"] {
                #expect(visible.range(of: marker, options: .caseInsensitive) == nil,
                        "\(language): \(visible)")
            }
        }
    }

    @Test("Retry-now help resolves all ten UI locales without fallback", arguments: AppLanguage.allCases)
    func retryNowTooltipLocalized(_ language: AppLanguage) {
        let expected = switch language {
        case .english: "Retry now"
        case .russian: "Повторить сейчас"
        case .spanish: "Reintentar ahora"
        case .french: "Réessayer maintenant"
        case .german: "Jetzt erneut versuchen"
        case .chineseSimplified: "立即重试"
        case .japanese: "今すぐ再試行"
        case .korean: "지금 다시 시도"
        case .portuguese: "Tentar novamente agora"
        case .arabic: "إعادة المحاولة الآن"
        }
        // GenerationStatusText uses L.t("Retry now"), which delegates to this exact resolver.
        // Explicit language avoids mutating global app preferences or concurrent tests.
        #expect(LocalizationRuntime.t("Retry now", language: language) == expected)
    }

    @Test("Empty library search status resolves all ten UI locales without fallback", arguments: AppLanguage.allCases)
    func noLibraryResultsLocalized(_ language: AppLanguage) {
        let expected = switch language {
        case .english: "No library items match your search."
        case .russian: "По вашему запросу в библиотеке ничего не найдено."
        case .spanish: "No se encontraron elementos de la biblioteca que coincidan con tu búsqueda."
        case .french: "Aucun élément de la bibliothèque ne correspond à votre recherche."
        case .german: "Keine Bibliothekseinträge entsprechen Ihrer Suche."
        case .chineseSimplified: "库中没有与搜索条件匹配的项目。"
        case .japanese: "検索に一致するライブラリ項目がありません。"
        case .korean: "검색과 일치하는 라이브러리 항목이 없습니다."
        case .portuguese: "Nenhum item da biblioteca corresponde à sua pesquisa."
        case .arabic: "لا توجد عناصر في المكتبة تطابق بحثك."
        }
        // The library status uses the existing L.t runtime; explicit language avoids global preferences.
        #expect(LocalizationRuntime.t("No library items match your search.", language: language) == expected)
    }

    @Test("GitHub publish wizard strings localized in both languages")
    func gitPublishWizardStrings() {
        let keys: [AppLocalizationKey] = [
            .gitInstallGHTitle, .gitInstallGHSubtitle, .gitInstallGHButton,
            .gitSignInTitle, .gitSignInSubtitle, .gitSignInButton,
            .gitCreateAndPush, .gitCancel, .gitInitSubtitle,
            .gitReviewComment, .gitReviewCommentPlaceholder, .gitReviewSummary,
            .gitCommitAndPush, .gitOpenGitHubDocs,
        ]
        for key in keys {
            let en = AppLocalization.string(key, language: .english)
            let ru = AppLocalization.string(key, language: .russian)
            #expect(!en.isEmpty)
            #expect(!ru.isEmpty)
        }
        #expect(AppLocalization.string(.gitSignInButton, language: .english) == "Sign in with browser")
        #expect(AppLocalization.string(.gitCommitAndPush, language: .russian) == "Коммит и пуш")
    }
}
