import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// The compiler is only worth anything if the send path and the settings
/// really use it. These tests read the wiring at the source level — the
/// project has no UI test target, and a deleted call site is exactly the
/// regression that "tests pass" would otherwise hide.
@MainActor
@Suite("Точечный контекст подключён к отправке и настройкам")
struct SendContextWiringTests {

    @Test("Отправка компилирует контекст асинхронно и не использует старый блок")
    func sendUsesCompiler() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("SendContextPreparationLogic.prepareAsync("))
        #expect(source.contains("attachedFiles: files"))
        #expect(source.contains("appState.beginContextCompilation(sessionID: sendSessionID)"))
        #expect(source.contains("appState.endContextCompilation(sessionID: sendSessionID)"))
        #expect(source.contains("SendContextPreparationLogic.contextParts("))
        #expect(!source.contains("ProjectContextGatherLogic"))
    }

    @Test("Пока контекст собирается, в поле ввода виден индикатор")
    func inputShowsLoader() throws {
        let source = try RepoRoot.inputViewsSourceText
        #expect(source.contains("var isCompilingContext: Bool"))
        #expect(source.contains("locCompilingPointContext"))
        #expect(source.contains("canSend: canSendNow"))
    }

    @Test("В настройках есть переключатели трёх режимов контекста")
    func settingsExposeToggle() throws {
        guard case .agent(let rows)? = ContextConfigurationPane.forTab(.agent) else {
            Issue.record("The Agent settings tab must contain its context mode rows")
            return
        }
        #expect(rows.map(\.mode) == [.normal, .pointContext, .orchestrator])
        #expect(rows.map(\.titleKey) == [.locContextModeNormal, .locPointContext, .locContextModeOrchestrator])
    }

    @Test("Память проекта загружается перед компиляцией и передаётся в пакет")
    func sendPassesMemories() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("DirectSendMemoryPreparation.collect("))
        #expect(source.contains("projectMemories = PointMaterialPreparation.relevant(memory.chunks, to: text)"))
        #expect(source.contains("generation: recordingOwner?.visit.generation"))
        #expect(source.contains("memories: projectMemories"))
        #expect(source.contains("case .remember(let fact)"))
        #expect(source.contains("rememberProjectFact"))
    }

    @Test("Ключи памяти переведены на все языки", arguments: AppLanguage.allCases)
    func memoryKeysAreLocalized(language: AppLanguage) throws {
        let keys: [AppLocalizationKey] = [
            .locMemorySaved, .locMemoryFailed, .locMemoryUsage, .locMemoryLoadFailed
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

    @Test("Без пакета кнопка «Контекст» показывает честную причину, а не фолбэк-часть")
    func noPackShowsHonestReasonInsteadOfFallback() throws {
        let source = try RepoRoot.chatPanelSourceText
        // Части берутся напрямую из реального пакета (пусто, когда пакета нет).
        #expect(source.contains("let contextParts = SendContextPreparationLogic.contextParts(preparation, enrichedText: guides.isEmpty ? nil : modelText)"))
        // Безусловная подстановка .compiledContext при пустом пакете должна
        // отсутствовать — иначе contextSummaryButton никогда не срабатывает.
        #expect(!source.contains("[.compiledContext(TurnDelivery.withSystem(sysPrompt"))
    }
}

/// The user's design (2026-11-03): the system instruction is built BEFORE the
/// context is compiled, so the pack can carry it and the context viewer shows
/// the whole payload (system + context + request) instead of only evidence.
@MainActor
@Suite("Системная инструкция собирается до контекста")
struct SendSystemPromptWiringTests {

    @Test("Системная инструкция передаётся в сборку контекста")
    func systemPromptReachesPreparation() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("systemPrompt: sysPrompt"))
        #expect(source.contains("skillsDirectory:"))
    }

    @Test("Пакет строится после системной инструкции, а не до неё")
    func systemPromptIsBuiltBeforePreparation() throws {
        let source = try RepoRoot.chatPanelSourceText
        let sysIndex = try #require(source.range(of: "let instruction = ChatPanelView.turnInstruction("))
        let textIndex = try #require(source.range(of: "let sysPrompt = instruction.text"))
        let prepIndex = try #require(source.range(of: "SendContextPreparationLogic.prepareAsync("))
        #expect(sysIndex.lowerBound < prepIndex.lowerBound)
        #expect(textIndex.lowerBound < prepIndex.lowerBound)
    }

    @Test("Harness выбирается по запросу, плану планировщика и истории чата")
    func harnessReceivesMessagePlanAndHistory() throws {
        let source = try RepoRoot.chatPanelSourceText
        let call = try #require(source.range(of: "ChatPanelView.turnInstruction("))
        let tail = String(source[call.upperBound...].prefix(700))
        #expect(tail.contains("message: text,"))
        #expect(tail.contains("localPlan: localPlan,"))
        #expect(tail.contains("priorTurns: priorTurnsForContext"))
        // В самой сборке «продолжай» опирается на предыдущий запрос.
        #expect(source.contains("previousRequest: HarnessDecisionLogic.previousRequest("))
    }

    @Test("Вкладки контекста показывают системную инструкцию")
    func contextSheetShowsSystemInstruction() throws {
        let source = try RepoRoot.messageRowSourceText
        #expect(source.contains("TurnPresentation.inspectionTabs("))
    }
}
