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

/// The real send/compiler and mounted context destination now have behavioral
/// coverage in TurnPlannerWiringRegressionTests, ContextInspectionTabsTests,
/// MessageContextDestinationTests and NativeMountedTaskGuidanceComposerTests.
/// Core keeps only its own data contracts; no dependency on Services/UI.
@MainActor
@Suite("Системная инструкция и фактический контекст")
struct SendSystemPromptWiringTests {
    @Test("Системный блок сохраняется отдельно в запросе и перед контекстом в аудите")
    func finalSystemAndContextBytes() throws {
        let system = "Final fixture system e\u{0301}"
        let request = "Question e\u{0301}"
        let text = "## Evidence\nFixture fact\n\n## Request\n" + request
        let pack = CompiledContextPack(sections: [.init(title: "Evidence", body: "Fixture fact"),
            .init(title: "Request", body: request)], citations: [], unknowns: [],
            manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 25,
            text: text, memoryIDs: [], ledgerSummary: nil, planStatus: nil, systemPrompt: system,
            language: .english)
        let wire = ChatHistoryBuilder.messages(systemPrompt: pack.systemPrompt, priorTurns: [], userText: pack.text)
        try #require(wire.count == 2)
        #expect(wire.map(\.role) == ["system", "user"])
        #expect(wire[0].content.utf8.elementsEqual(system.utf8))
        #expect(wire[1].content.utf8.elementsEqual(text.utf8))
        #expect(!wire[1].content.contains(system))
        #expect(pack.auditText.utf8.elementsEqual(("## System instruction\n" + system + "\n\n" + text).utf8))
    }

    @Test("Harness использует фактическую историю автора и проверенный локальный план")
    func harnessReceivesMessagePlanAndHistory() {
        let previous = "исправь ошибку сериализации"
        let continuation = "продолжай"
        let history = [
            ChatHistoryBuilder.Turn(role: "user", content: "объясни как работает отправка", isFinished: true),
            .init(role: "user", content: previous, isFinished: true),
            .init(role: "assistant", content: "Output", isFinished: true),
            .init(role: "user", content: continuation, isFinished: true),
            .init(role: "user", content: "Incomplete other request", isFinished: false)
        ]
        let subject = HarnessDecisionLogic.previousRequest(turns: history, current: continuation)
        #expect(subject == previous)
        let inherited = TaskInstructionCatalog.harness(message: continuation, previousRequest: subject)
        #expect(inherited.changesCode && inherited.tools.contains(.editFile))
        let guidance = "Compare current source and observed evidence."
        let plan = LocalQueryPlan(intent: .review, terms: ["parser"], symbols: [], files: [], memoryTags: [],
            instructions: [guidance], modules: [.analysis])
        let selected = TaskInstructionCatalog.harness(message: "Review the Swift parser",
            localPlan: .init(plan: plan, status: .local(model: "fixture"), dropped: []), previousRequest: subject)
        #expect(selected.intent == .review && selected.source == .planner)
        #expect(selected.usesPlannerInstructions && selected.instructions.contains(guidance))
        #expect(!selected.changesCode && !selected.tools.contains(.writeFile))
    }
}
