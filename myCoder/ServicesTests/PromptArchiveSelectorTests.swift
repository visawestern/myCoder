import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Выбор разрешённых архивом фрагментов: белый список, бюджет, приоритет.
@Suite("Архив промптов — выбор и реестр")
struct PromptArchiveSelectorTests {

    private func fragment(_ id: String, bytes: Int = 100) -> PromptFragment {
        PromptFragment(id: id, file: "\(id).md", category: "system-prompt",
                       topic: id, name: id, description: "desc",
                       ccVersion: "2.1.0", meta: [:], sha256: "0",
                       body: String(repeating: "x", count: bytes))
    }

    private func decision(intent: LocalQueryIntent,
                          changesCode: Bool,
                          modules: Set<TaskHarnessModule> = [],
                          subagents: Bool = false) -> HarnessDecision {
        var moduleSet = modules
        if changesCode { moduleSet.insert(.codeChange) } else { moduleSet.insert(.analysis) }
        var tools: [WebEmulatedTool] = [.readFile]
        if changesCode { tools.append(.writeFile) }
        if subagents { tools.append(.task) }
        return HarnessDecision(
            intent: intent,
            profile: .full,
            modules: moduleSet,
            instructions: [],
            usesPlannerInstructions: false,
            source: .catalog,
            reason: "test",
            isGeneral: false,
            tools: tools)
    }

    private var allAllowed: [String: PromptFragment] {
        Dictionary(uniqueKeysWithValues:
            PromptArchiveReview.allowedIDsOrdered.map { ($0, fragment($0)) })
    }

    // MARK: - Registry completeness against the real bundle

    @Test("белый список архива: ровно 26 id, все есть в снапшоте, ни одного шаблона")
    func allowedListIsRealAndTemplateFree() throws {
        let snapshot = try PromptArchiveBundle.load()
        let byID = Dictionary(uniqueKeysWithValues: snapshot.fragments.map { ($0.id, $0) })
        #expect(PromptArchiveReview.allowed.count == 26)
        for entry in PromptArchiveReview.allowed {
            let fragment = try #require(byID[entry.id], "в архиве нет \(entry.id)")
            #expect(!fragment.isTemplate, "\(entry.id) — шаблон, нельзя в промпт")
            #expect(fragment.bytes <= PromptArchiveReview.maxFragmentBytes)
            #expect(!entry.reason.isEmpty)
        }
    }

    @Test("явные исключения ссылаются на существующие фрагменты")
    func excludedIDsExist() throws {
        let snapshot = try PromptArchiveBundle.load()
        let ids = Set(snapshot.fragments.map(\.id))
        for key in PromptArchiveReview.excluded.keys {
            #expect(ids.contains(key), "исключённый id не найден в архиве: \(key)")
        }
    }

    @Test("вердикт: белый список → allowed, прочие — excluded/runtimeBound")
    func verdicts() {
        let allowedID = PromptArchiveReview.allowedIDsOrdered[0]
        #expect(PromptArchiveReview.verdict(id: allowedID).label == "allowed")
        #expect(PromptArchiveReview.verdict(id: "no-such-fragment-id").label == "runtime_bound")
        #expect(PromptArchiveReview.verdict(id: "system-prompt-communication-style").label == "excluded")
        // Шаблон никогда не allowed.
        let template = PromptFragment(id: "system-prompt-act-when-ready", file: "f", category: "system-prompt",
                                      topic: "act-when-ready", name: "n", description: "d",
                                      ccVersion: "1", meta: [:], sha256: "x", body: "текст ${VAR} ещё")
        #expect(!PromptArchiveReview.isAllowed(id: "system-prompt-act-when-ready", fragment: template))
    }

    // MARK: - Selector mechanics

    @Test("ход с правками кода выбирает правила кода")
    func codeChangePicksCodeRules() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .fix, changesCode: true),
                message: "почини падение", isContinuation: false,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        let ids = selection.fragments.map(\.id)
        #expect(ids.contains("system-prompt-doing-tasks-security"))
        #expect(ids.contains("system-prompt-prefer-editing-existing-files"))
    }

    @Test("ревью выбирает три угла ревью, без правил кода")
    func reviewPicksReviewAngles() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .review, changesCode: false, modules: [.analysis]),
                message: "посмотри дифф", isContinuation: false,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        let ids = selection.fragments.map(\.id)
        #expect(ids.contains("skill-code-review-correctness-finder-angles"))
        #expect(ids.contains("skill-code-review-language-and-wrapper-correctness-angles"))
        #expect(ids.contains("skill-code-review-efficiency-dimension"))
        #expect(!ids.contains("system-prompt-doing-tasks-security"))
    }

    @Test("веб-ход добавляет правило о недоверии внешним данным")
    func webTurnAddsUntrustedInputRule() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .add, changesCode: true, modules: [.web]),
                message: "добавь парсер страницы", isContinuation: false,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        #expect(selection.fragments.map(\.id).contains("system-prompt-untrusted-external-input-guidance"))
    }

    @Test("интерфейсный ход добавляет проверку в живом браузере")
    func interfaceTurnAddsBrowserVerification() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .add, changesCode: true, modules: [.interface]),
                message: "добавь кнопку в настройки", isContinuation: false,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        #expect(selection.fragments.map(\.id).contains("system-prompt-frontend-browser-verification"))
    }

    @Test("продолжение добавляет непрерывность одобрения; цель — автономию")
    func continuationAndGoalPicks() {
        let continuation = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .add, changesCode: true),
                message: "продолжай", isContinuation: true,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        #expect(continuation.fragments.map(\.id).contains("system-prompt-task-approval-continuity"))

        let goal = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .add, changesCode: true),
                message: "работай до конца", isContinuation: false,
                isGoalTurn: true, plannerPicks: []),
            fragmentsByID: allAllowed)
        #expect(goal.fragments.map(\.id).contains("system-prompt-autonomous-operation-guidelines"))
    }

    @Test("выбор планировщика: белый список уважается, чужие id отбрасываются")
    func plannerPicksAreFiltered() {
        let allowed = PromptArchiveReview.allowedIDsOrdered[0]
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .add, changesCode: true),
                message: "сделай", isContinuation: false,
                isGoalTurn: false,
                plannerPicks: [allowed, "system-prompt-does-not-exist"]),
            fragmentsByID: allAllowed)
        #expect(selection.fragments.map(\.id).contains(allowed))
        #expect(!selection.fragments.contains { $0.id == "system-prompt-does-not-exist" })
        #expect(selection.omitted.contains("system-prompt-does-not-exist"))
    }

    @Test("бюджет: не больше 4 фрагментов и не больше 3,2 КБ")
    func budgetIsEnforced() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .fix, changesCode: true, modules: [.interface, .web], subagents: true),
                message: "почини и доделай", isContinuation: true,
                isGoalTurn: true, plannerPicks: [PromptArchiveReview.allowedIDsOrdered[0],
                                                 PromptArchiveReview.allowedIDsOrdered[1]]),
            fragmentsByID: allAllowed)
        #expect(selection.fragments.count <= PromptArchiveSelector.maxFragments)
        #expect(selection.textBytes <= PromptArchiveSelector.maxBytes)
        #expect(!selection.omitted.isEmpty)
    }

    @Test("рендер: заголовок с источником и каждый фрагмент со своим id")
    func renderCarriesAttribution() {
        let selection = PromptArchiveSelector.select(
            candidates: PromptArchiveSelector.candidates(
                decision: decision(intent: .fix, changesCode: true),
                message: "почини", isContinuation: false,
                isGoalTurn: false, plannerPicks: []),
            fragmentsByID: allAllowed)
        let text = PromptArchiveSelector.render(selection)
        #expect(text.contains("Reference guidance"))
        #expect(text.contains("MIT"))
        for fragment in selection.fragments {
            #expect(text.contains("(archive: \(fragment.id))"))
        }
    }

    @Test("TurnDelivery: блок архива появляется с готовым выбором и отсутствует при disabled")
    func turnDeliveryInjectsArchiveBlock() {
        let plannerPick = PromptArchiveReview.allowedIDsOrdered[0]
        let fragment = PromptFragment(id: plannerPick, file: "f.md", category: "system-prompt",
                                      topic: "t", name: "n", description: "d",
                                      ccVersion: "1", meta: [:], sha256: "0", body: "archive body text")
        let selection = PromptArchiveSelector.Selection(
            fragments: [fragment], reasons: [plannerPick: "test"], omitted: [])
        let withArchive = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "m"),
            userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, message: "почини тесты",
            archive: .selection(selection))
        #expect(withArchive.text.contains("archive body text"))
        #expect(withArchive.blocks.contains { $0.title == "Reference guidance" })

        let without = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "m"),
            userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, message: "почини тесты",
            archive: .disabled)
        #expect(!without.blocks.contains { $0.title == "Reference guidance" })
    }
}
