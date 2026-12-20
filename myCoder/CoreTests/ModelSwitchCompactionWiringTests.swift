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

    @Test("Уведомление наблюдается в GenerationState и доступно через AppState")
    func noticeUsesObservableGenerationState() throws {
        let app = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState.swift")
        let generation = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/GenerationState.swift")
        let usesGeneration = matches(#"let\s+generation\s*=\s*GenerationState\(\s*\)"#, in: app)
        #expect(usesGeneration)
        let isObservable = matches(#"@Observable\s+(?:@MainActor\s+)?package\s+final\s+class\s+GenerationState\b"#, in: generation)
        #expect(isObservable)
        let notice = #"var\s+modelSwitchCompactionNotice:\s*ModelSwitchCompactionNotice\?\s*"#
        let storesNotice = matches(notice + #"=\s*nil\b"#, in: generation)
        let ignoresNotice = matches(#"@ObservationIgnored\s+(?:package\s+)?"# + notice, in: generation)
        #expect(storesNotice)
        #expect(!ignoresNotice)
        let getter = #"get\s*\{\s*generation\.modelSwitchCompactionNotice\s*\}\s*"#
        let setter = #"set\s*\{\s*generation\.modelSwitchCompactionNotice\s*=\s*newValue\s*\}\s*"#
        let forwardsNotice = matches(notice + #"\{\s*"# + getter + setter + #"\}"#, in: generation)
        #expect(forwardsNotice)
    }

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

    @Test("Баннер показывает стоп, откат, повтор и выбор модели")
    func bannerHasAllActions() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelSwitchCompactionBanner.swift")
        #expect(source.contains("onStop"))
        #expect(source.contains("onRollback"))
        #expect(source.contains("onRetry"))
        #expect(source.contains("onChooseModel"))
        #expect(source.contains("notice.alternatives"))
    }

    @Test("Выход с большим окном ищется во всех провайдерах, а не только в текущем")
    func alternativesAreCollectedAcrossProviders() throws {
        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains("appState.modelSwitchCompactionCandidates"))

        let state = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+ModelSwitchCandidates.swift")
        #expect(state.contains("var modelSwitchCompactionCandidates"))
        #expect(state.contains("serverProviders"))
        #expect(state.contains("customProviders"))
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

    @Test("Подписи сжатия переведены на все языки")
    func compactionLabelsAreLocalized() throws {
        let source = try RepoRoot.localizationSourceText
        for key in ["locModelSwitchCompactionTitle",
                    "locModelSwitchCompactionStop",
                    "locModelSwitchCompactionRollback",
                    "locModelSwitchCompactionRetry",
                    "locModelSwitchCompactionChooseModel",
                    "locModelSwitchCompactionDismiss",
                    "locModelSwitchCompactionPending",
                    "locModelSwitchCompactionRunning",
                    "locModelSwitchCompactionCompacted",
                    "locModelSwitchCompactionCancelled",
                    "locModelSwitchCompactionFailed",
                    "locModelSwitchCompactionRolledBack",
                    "locModelSwitchCompactionDetails",
                    "locModelSwitchCompactionNoAlternative",
                    "locModelSwitchCompactionModelFormat"] {
            #expect(source.contains("\"\(key)\""))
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

    @Test("Прямой запрос сводки использует выделенное время ожидания")
    func summaryRequestHasItsOwnTimeout() throws {
        let panel = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Compaction.swift")
        let usesSummaryFactory = matches(#"return\s+ConversationSummarizer\s*\.\s*openAICompatibleTransport\s*\("#, in: panel)
        #expect(usesSummaryFactory)
        let service = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/ConversationSummarizer+Direct.swift")
        let constructor = #"transport:\s*URLSessionDirectChatTransport\(\s*timeout:\s*"#
        let timeout = #"ConversationCompactionLogic\.summaryRequestTimeout\s*\)"#
        let usesSummaryTimeout = matches(constructor + timeout, in: service)
        #expect(usesSummaryTimeout)
    }

    private func matches(_ pattern: String, in source: String) -> Bool {
        source.range(of: pattern, options: .regularExpression) != nil
    }
}
