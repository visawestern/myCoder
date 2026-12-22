import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// The model-switch compaction is a cross-cutting feature: the decision lives
/// in pure logic, the state in AppState, the control in the chat panel and the
/// visible actions in a banner. These tests read the wiring at the source
/// level — the project has no UI test target, and a deleted call site is
/// exactly the regression "the logic tests pass" would otherwise hide.
@MainActor
@Suite("Сжатие при смене модели подключено к приложению")
struct ModelSwitchCompactionWiringTests {

    @Test("Чат реагирует на смену модели и решает по чистой логике")
    func chatHandlesModelSwitch() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains(".onChange(of: appState.effectiveSelectedModel())"))
        #expect(source.contains("ModelSwitchCompactionLogic.notice("))
        // The candidates come from every provider — the panel does not build
        // them from the current provider alone.
        #expect(source.contains("appState.modelSwitchCompactionCandidates"))
    }

    @Test("Сжатие останавливается, откатывается и повторяется")
    func compactionCanBeControlled() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("stopModelSwitchCompaction"))
        #expect(source.contains("rollbackModelSwitchCompaction"))
        #expect(source.contains("retryModelSwitchCompaction"))
        #expect(source.contains("messageStore.remove(id:"))
    }

    @Test("Отправка ждёт незавершённое сжатие перед тем, как продолжить")
    func sendWaitsForCompaction() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("await modelSwitchCompactionTask?.value"))
        #expect(source.contains("ModelSwitchCompactionLogic.blocksSend("))
    }

    @Test("Панель чата использует общий список альтернатив")
    func panelUsesCompactionCandidates() throws {
        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains("appState.modelSwitchCompactionCandidates"))
    }

    @Test("Выбор модели с большим окном переключает провайдера вместе с моделью")
    func choosingAnAlternativeSwitchesTheProvider() throws {
        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains("func chooseLargerModel(_ candidate: ModelSwitchCompactionLogic.Candidate)"))
        #expect(panel.contains("appState.selectProvider(candidate.providerID)"))
        #expect(panel.contains("appState.selectModel(candidate.id)"))
    }

    @Test("Баннер вставлен над композером")
    func bannerSitsAboveTheComposer() throws {
        let source = try RepoRoot.chatPanelSourceText
        let banner = try #require(source.range(of: "ModelSwitchCompactionBanner("))
        let composer = try #require(source.range(of: "BottomInputBar("))
        #expect(banner.lowerBound < composer.lowerBound)
    }

    @Test("Подписи сжатия переведены на все языки", arguments: AppLanguage.allCases)
    func compactionLabelsAreLocalized(language: AppLanguage) throws {
        let keys: [AppLocalizationKey] = [
            .locModelSwitchCompactionTitle, .locModelSwitchCompactionStop,
            .locModelSwitchCompactionRollback, .locModelSwitchCompactionRetry,
            .locModelSwitchCompactionChooseModel, .locModelSwitchCompactionDismiss,
            .locModelSwitchCompactionPending, .locModelSwitchCompactionRunning,
            .locModelSwitchCompactionCompacted, .locModelSwitchCompactionCancelled,
            .locModelSwitchCompactionFailed, .locModelSwitchCompactionRolledBack,
            .locModelSwitchCompactionDetails, .locModelSwitchCompactionNoAlternative,
            .locModelSwitchCompactionModelFormat
        ]
        let code = String(language.localeIdentifier.prefix { $0 != "_" && $0 != "-" })
        for key in keys {
            // English fallback must not conceal a missing catalog entry.
            let configured = try #require(AppLocalization.translations[key.rawValue]?[code],
                                          "Нет перевода \(key.rawValue) для \(code)")
            #expect(!configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(configured != key.rawValue)
            #expect(LocalizationRuntime.t(key.rawValue, language: language) == configured)
        }
    }

    @Test("Сжатие управляется и по HTTP, а не только кнопками баннера")
    func compactionIsControllableOverHTTP() throws {
        let router = try RepoRoot.sourceText("myCoder/Sources/UILayer/Services/AppActionRouter.swift")
        #expect(router.contains("context.compaction.stop"))
        #expect(router.contains("context.compaction.rollback"))
        #expect(router.contains("context.compaction.retry"))
        #expect(router.contains("context.compaction.chooseModel"))
        #expect(router.contains(".apiCompactionControlRequested"))

        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains(".apiCompactionControlRequested"))
        #expect(panel.contains("handleAPICompactionControl"))
        #expect(panel.contains("case \"chooseModel\""))
    }

    @Test("Панель отправляет прямой запрос через штатный построитель сводки")
    func summaryUsesDirectFactory() throws {
        let panel = try RepoRoot.chatPanelSourceText
        let usesSummaryFactory = matches(#"return\s+ConversationSummarizer\s*\.\s*openAICompatibleTransport\s*\("#, in: panel)
        #expect(usesSummaryFactory)
    }

    private func matches(_ pattern: String, in source: String) -> Bool {
        source.range(of: pattern, options: .regularExpression) != nil
    }
}
