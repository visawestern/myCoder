import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Непокрытые ветви `ContextAssemblyLogLogic`: пустой запрос, повторное
/// заполнение settle, set по отсутствующему ключу, все варианты	result-
/// функций и причины пропуска planning. Чистая логика, без сети/UI.
@MainActor
@Suite("Журнал сборки контекста — граничные ветви")
struct ContextAssemblyLogEdgeTests {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func facts(
        status: SendContextStatus,
        pack: CompiledContextPack?,
        projectRoot: String = "/tmp/p",
        contextEnabled: Bool = true,
        plannerEnabled: Bool = true,
        impact: ImpactReport? = nil,
        impactTimedOut: Bool = false,
        systemPromptBytes: Int = 120,
        historyTurnCount: Int = 3
    ) -> ContextAssemblyLogLogic.Facts {
        ContextAssemblyLogLogic.Facts(
            preparation: SendContextPreparation(
                modelText: pack?.text ?? "q", pack: pack, warning: nil, status: status
            ),
            projectRoot: projectRoot,
            contextEnabled: contextEnabled,
            plannerEnabled: plannerEnabled,
            impact: impact,
            impactTimedOut: impactTimedOut,
            systemPromptBytes: systemPromptBytes,
            historyTurnCount: historyTurnCount
        )
    }

    private func emptyPack() -> CompiledContextPack {
        CompiledContextPack(
            sections: [], citations: [], unknowns: [],
            manifest: ContextManifest(included: [], dropped: [], considered: 1),
            estimatedTokens: 1, text: "q", memoryIDs: [], ledgerSummary: nil,
            planStatus: nil, systemPrompt: nil
        )
    }

    // MARK: - Lifecycle

    @Test("begin: пустой запрос и проект без пути — честные подписи")
    func beginEmptyRequestAndNoProject() {
        let log = ContextAssemblyLogLogic.begin(message: "  \n ", projectRoot: "", now: now)
        let entry = try! #require(log.entries.first)
        #expect(entry.request == "(пустой запрос)")
        #expect(entry.processing.contains("проект не открыт"))
    }

    @Test("settle: не-running строка с пустыми полями дополняет запрос/обработку, но не результат")
    func settleFillsRequestAndProcessingOnDoneEntry() {
        let bare = ContextAssemblyLogLogic.Entry(
            key: "stage", title: "Стадия", request: "", processing: "",
            result: "уже есть", status: .done, startedAt: now
        )
        let log = ContextAssemblyLogLogic.Log(
            entries: [bare], isRunning: false, startedAt: now, finishedAt: now, summary: ""
        )
        let settled = ContextAssemblyLogLogic.settle(
            key: "stage", title: "Стадия",
            request: "новый запрос", processing: "обработка",
            result: "не должен перезаписать", status: .warning,
            now: now, in: log
        )
        let entry = try! #require(settled.entries.first)
        #expect(entry.result == "уже есть")
        #expect(entry.status == .done)
        #expect(entry.request == "новый запрос")
        #expect(entry.processing == "обработка")
    }

    @Test("settle: новая строка с пустым результатом получает честную заглушку")
    func settleNewEntryEmptyResult() {
        let log = ContextAssemblyLogLogic.settle(key: "new", title: "Новая",
                                                 result: "", status: .running, now: now,
                                                 in: .empty)
        #expect(log.entries.count == 1)
        #expect(log.entries[0].result.contains("не завершила"))
    }

    @Test("set: отсутствующий ключ — no-op")
    func setMissingKeyNoop() {
        let log = ContextAssemblyLogLogic.set(key: "missing", result: "x", status: .done,
                                              now: now, in: .empty)
        #expect(log.entries.isEmpty)
    }

    // MARK: - Finalize reasons

    @Test("finalize: чат без проекта — причина пропуска планировщика")
    func finalizeProjectlessPlannerReason() {
        let log = ContextAssemblyLogLogic.begin(message: "q", projectRoot: "", now: now)
        let done = ContextAssemblyLogLogic.finalize(
            log: log,
            facts: facts(status: .projectless, pack: nil, projectRoot: "", systemPromptBytes: 0),
            now: now
        )
        let planner = try! #require(done.entries.first { $0.key == ContextAssemblyLogLogic.planningKey })
        #expect(planner.status == .skipped)
        #expect(planner.result.contains("без проекта"))
        let system = try! #require(done.entries.first { $0.key == ContextAssemblyLogLogic.systemKey })
        #expect(system.status == .warning)
        #expect(system.result.contains("пуста"))
    }

    @Test("finalize: планировщик выключен — отдельная причина")
    func finalizePlannerDisabledReason() {
        let log = ContextAssemblyLogLogic.begin(message: "q", projectRoot: "/tmp/p", now: now)
        let done = ContextAssemblyLogLogic.finalize(
            log: log,
            facts: facts(status: .disabled, pack: nil, plannerEnabled: false),
            now: now
        )
        let planner = try! #require(done.entries.first { $0.key == ContextAssemblyLogLogic.planningKey })
        #expect(planner.result.contains("планировщик"))
    }

    // MARK: - Result helpers

    @Test("planningResult: nil и локальный план")
    func planningResultBranches() {
        let nilResult = ContextAssemblyLogLogic.planningResult(nil)
        #expect(nilResult.1 == .warning)
        #expect(nilResult.0.contains("детерминированный"))

        let local = LocalQueryPlanResult(plan: nil, status: .local(model: "m"), dropped: [])
        let localResult = ContextAssemblyLogLogic.planningResult(local)
        #expect(localResult.1 == .done)
    }

    @Test("skillsResult: без скиллов — warning")
    func skillsResultEmpty() {
        let (text, status) = ContextAssemblyLogLogic.skillsResult(sections: [
            ContextSection(title: "Запрос", body: "q")
        ])
        #expect(status == .warning)
        #expect(text.contains("нет"))
    }

    @Test("graphResult: нет секции и пустой граф")
    func graphResultBranches() {
        let missing = ContextAssemblyLogLogic.graphResult(sections: [])
        #expect(missing.1 == .warning)
        #expect(missing.0.contains("не добавлена"))

        let empty = ContextAssemblyLogLogic.graphResult(sections: [
            ContextSection(title: "Граф кода", body: "нет символов, подходящих под запрос")
        ])
        #expect(empty.1 == .warning)
        #expect(empty.0.contains("пуст"))

        let full = ContextAssemblyLogLogic.graphResult(sections: [
            ContextSection(title: "Граф кода", body: "func foo")
        ])
        #expect(full.1 == .done)
        #expect(full.0 == "func foo")
    }

    @Test("F3: graphResult показывает настоящую ошибку графа")
    func graphResultShowsRealFailure() {
        let failed = ContextAssemblyLogLogic.graphResult(
            sections: [], unknowns: ["граф кода недоступен: database is locked"])
        #expect(failed.1 == .failed)
        #expect(failed.0.contains("database is locked"))
    }

    @Test("F5: пустое состояние задачи на первом ходе — не предупреждение")
    func ledgerResultFirstTurn() {
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: nil, isFirstTurn: true).1 == .done)
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: "", isFirstTurn: false).1 == .warning)
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: "цель", isFirstTurn: false).1 == .done)
    }

    @Test("F3: запасной запрос графа из имён кандидатов")
    func graphFocusQueryFromCandidates() {
        let query = TurnEvidence.graphFocusQuery([
            "myCoder/Sources/UILayer/Views/ChatPanelView+Window.swift", "loadOlderPage", "ab", "loadOlderPage"
        ])
        #expect(query == "ChatPanelView+Window loadOlderPage")
        #expect(TurnEvidence.graphFocusQuery([]).isEmpty)
    }

    @Test("F3: граф кода переиндексируется, когда отстал от файлового индекса")
    func codeIndexFreshness() {
        let state = CodeIndexFileState(path: "a.swift", language: "swift", hash: "h1",
                                       size: 3, mtime: 0, isStale: false)
        let same = FileIndexRecord(path: "a.swift", hash: "h1", size: 3, lastModified: 0,
                                   language: "swift", searchableText: "foo")
        let changed = FileIndexRecord(path: "a.swift", hash: "h2", size: 3, lastModified: 0,
                                      language: "swift", searchableText: "foo")
        let added = FileIndexRecord(path: "b.swift", hash: "h3", size: 3, lastModified: 0,
                                    language: "swift", searchableText: "bar")
        #expect(!CodeIndexFreshness.needsReindex(states: ["a.swift": state], records: [same]))
        #expect(CodeIndexFreshness.needsReindex(states: ["a.swift": state], records: [changed]))
        #expect(CodeIndexFreshness.needsReindex(states: ["a.swift": state], records: [same, added]))
        #expect(!CodeIndexFreshness.needsReindex(states: ["a.swift": state], records: []))
    }

    @Test("filesResult: include + dropped + unknowns")
    func filesResultAllFields() {
        let manifest = ContextManifest(
            included: ["A.swift", "B.swift"],
            dropped: [DroppedSource(path: "C.swift", reason: "бюджет")],
            considered: 5
        )
        let (text, status) = ContextAssemblyLogLogic.filesResult(manifest: manifest,
                                                                 unknowns: ["пробел в индексе"])
        #expect(status == .warning)
        #expect(text.contains("Файлов в пакете: 2"))
        #expect(text.contains("C.swift"))
        #expect(text.contains("пробел в индексе"))
    }

    @Test("impactResult: непустой отчёт со связями и зависимостями")
    func impactResultFullReport() {
        let dep = ImpactDependency(
            name: "load", kind: "func", path: "Store.swift", startLine: 12, endLine: 20,
            edge: .calls, confidence: .exact, depth: 1, isTest: false
        )
        let report = ImpactReport(
            triggers: ["load"], affected: [], dependents: [dep],
            fates: [ImpactFate(dependency: dep, question: "проверить?")],
            order: ["шаг"], questions: ["вопрос"], refs: []
        )
        let (text, status) = ContextAssemblyLogLogic.impactResult(report, timedOut: false)
        #expect(status == .done)
        #expect(text.contains("load"))
        #expect(text.contains("Store.swift:12"))
        #expect(text.contains("Признаки изменения"))
    }

    @Test("packResult: нет пакета — статусы failed/skipped/warning")
    func packResultNoPackStatuses() {
        let failed = ContextAssemblyLogLogic.packResult(
            SendContextPreparation(modelText: "q", pack: nil, warning: nil, status: .failed)
        )
        #expect(failed.1 == .failed)
        let projectless = ContextAssemblyLogLogic.packResult(
            SendContextPreparation(modelText: "q", pack: nil, warning: nil, status: .projectless)
        )
        #expect(projectless.1 == .skipped)
        let noEvidence = ContextAssemblyLogLogic.packResult(
            SendContextPreparation(modelText: "q", pack: nil, warning: nil, status: .noEvidence)
        )
        #expect(noEvidence.1 == .warning)
    }

    @Test("packResult: пакет с ledger/unknowns/warning и статус noEvidence")
    func packResultFullPack() {
        let pack = CompiledContextPack(
            sections: [], citations: [], unknowns: ["пробел"],
            manifest: ContextManifest(included: ["A.swift"], dropped: [], considered: 1),
            estimatedTokens: 1, text: "q", memoryIDs: [], ledgerSummary: "есть",
            planStatus: nil, systemPrompt: nil
        )
        let prep = SendContextPreparation(modelText: "q", pack: pack, warning: "внимание",
                                          status: .noEvidence)
        let (text, status) = ContextAssemblyLogLogic.packResult(prep)
        #expect(status == .warning)
        #expect(text.contains("Состояние задачи: есть"))
        #expect(text.contains("Пробелы: 1"))
        #expect(text.contains("внимание"))
    }
}
