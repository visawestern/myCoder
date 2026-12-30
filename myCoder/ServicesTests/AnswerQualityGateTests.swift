import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Owner design (2026-11-04): after the big model finishes its answer, the
/// internal model re-reviews the work as a devil's advocate. Below 95/100
/// with an unfinished plan and a standing "don't stop until the plan is
/// done" order, the analysis goes back into the model automatically; the
/// loop stops only when the user's help is critically required or the depth
/// cap is hit. These tests pin the pure logic of that gate.
@MainActor
@Suite("Гейт качества ответа — адвокат дьявола")
struct AnswerQualityGateTests {

    private func item(_ id: String, _ status: String) -> PlanTodoItem {
        PlanTodoItem(id: id, title: id, status: status,
                     todoStatus: PlanTodoBridge.todoStatus(for: status),
                     dependsOn: [], acceptanceCriteria: [], isActive: status == "running")
    }

    private let lowVerdictJSON = """
    Разбор выполнен.
    ```json
    {"score": 87, "findings": ["фикс применён"], "missing": ["тесты не прогнаны", "UI не обновлён"], "requiresUser": false, "reason": "план не закрыт"}
    ```
    """

    // MARK: - Standing order detection

    @Test("Приказ «не останавливайся пока план не выполнится» распознаётся в RU и EN")
    func detectsNoStopOrder() {
        #expect(AnswerQualityGate.userOrderedNoStop(in: "Не останавливайся пока весь план не выполнится"))
        #expect(AnswerQualityGate.userOrderedNoStop(in: "не останавливайся пока не доделаешь всё до конца"))
        #expect(AnswerQualityGate.userOrderedNoStop(in: "продолжай без пауз, пока план не выполнен полностью"))
        #expect(AnswerQualityGate.userOrderedNoStop(in: "don't stop until the whole plan is done"))
        #expect(AnswerQualityGate.userOrderedNoStop(in: "Do not stop until every task is complete."))
        #expect(!AnswerQualityGate.userOrderedNoStop(in: "объясни, почему падает тест"))
        #expect(!AnswerQualityGate.userOrderedNoStop(in: "сначала останови движок, потом чини"))
        #expect(!AnswerQualityGate.userOrderedNoStop(in: "стоп, я передумал"))
    }

    // MARK: - Plan completeness

    @Test("План выполнен, когда нет открытых задач")
    func planCompleteness() {
        #expect(AnswerQualityGate.planIsComplete(items: []), "нет плана — ждать нечего")
        #expect(AnswerQualityGate.planIsComplete(items: [item("T1", "done"), item("T2", "skipped")]))
        #expect(!AnswerQualityGate.planIsComplete(items: [item("T1", "done"), item("T2", "pending")]))
        #expect(!AnswerQualityGate.planIsComplete(items: [item("T1", "running")]))
        #expect(!AnswerQualityGate.planIsComplete(items: [item("T1", "failed")]))
        #expect(!AnswerQualityGate.planIsComplete(items: [item("T1", "blocked")]))
    }

    // MARK: - Verdict parsing

    @Test("Вердикт вытаскивается из JSON, даже завёрнутого в markdown")
    func parsesVerdict() throws {
        let verdict = try #require(AnswerQualityGate.parseVerdict(from: lowVerdictJSON))
        #expect(verdict.score == 87)
        #expect(verdict.findings == ["фикс применён"])
        #expect(verdict.missing == ["тесты не прогнаны", "UI не обновлён"])
        #expect(verdict.requiresUser == false)
        #expect(verdict.reason == "план не закрыт")
    }

    @Test("Мусорный ответ — nil, а не выдуманная оценка")
    func garbageIsNotAVerdict() {
        #expect(AnswerQualityGate.parseVerdict(from: "не могу оценить") == nil)
        #expect(AnswerQualityGate.parseVerdict(from: "{\"score\": \"высокая\"}") == nil)
        #expect(AnswerQualityGate.parseVerdict(from: "") == nil)
    }

    @Test("Оценка зажата в 0…100")
    func scoreIsClamped() throws {
        let high = try #require(AnswerQualityGate.parseVerdict(from: #"{"score": 140}"#))
        #expect(high.score == 100)
        let low = try #require(AnswerQualityGate.parseVerdict(from: #"{"score": -7}"#))
        #expect(low.score == 0)
    }

    // MARK: - Decision

    private let lowVerdict = QualityGateVerdict(
        score: 87, findings: ["фикс применён"],
        missing: ["тесты не прогнаны"], requiresUser: false, reason: "план не закрыт"
    )
    private var openPlan: [PlanTodoItem] { [item("T1", "done"), item("T2", "running")] }
    private var closedPlan: [PlanTodoItem] { [item("T1", "done")] }

    @Test("Оценка ≥ 95 или выполненный план — принимаем")
    func acceptWhenGoodOrDone() {
        if case .accept = AnswerQualityGate.decision(
            verdict: QualityGateVerdict(score: 95, findings: [], missing: [],
                                        requiresUser: false, reason: ""),
            planComplete: false, noStopOrdered: true) {} else {
            Issue.record("95 должен приниматься")
        }
        if case .accept = AnswerQualityGate.decision(
            verdict: lowVerdict, planComplete: true, noStopOrdered: true) {} else {
            Issue.record("выполненный план должен приниматься")
        }
    }

    @Test("< 95, план не готов, приказ был — авто-продолжение с полным разбором")
    func continueWhenBelowThresholdAndOrdered() throws {
        let decision = AnswerQualityGate.decision(
            verdict: lowVerdict, planComplete: false, noStopOrdered: true)
        guard case .continueTurn(let feedback) = decision else {
            Issue.record("ожидалось авто-продолжение")
            return
        }
        let header = try #require(feedback.split(separator: "\n", maxSplits: 1).first)
        #expect(header.hasPrefix("[Авто-продолжение: контроль качества] "))
        #expect(header.contains("Приёмка не пройдена"))
        #expect(feedback.contains("87"))
        #expect(feedback.contains("1. тесты не прогнаны"))
        // Строгий приёмщик без понуканий: ни пересказа сделанного, ни
        // «команды останавливаться не было».
        #expect(!feedback.contains("фикс применён"))
        #expect(!feedback.contains("команды останавливаться"))
    }

    @Test("Ревьюер не назвал недочётов — принимаем, а не гоняем модель вслепую")
    func acceptWhenNothingConcreteIsMissing() {
        let verdict = QualityGateVerdict(score: 80, findings: ["всё сделано"], missing: [],
                                         requiresUser: false, reason: "")
        if case .accept = AnswerQualityGate.decision(
            verdict: verdict, planComplete: false, noStopOrdered: true) {} else {
            Issue.record("без конкретных недочётов продолжения быть не должно")
        }
    }

    @Test("Раунд доработки не поднял оценку — цикл останавливается и решает пользователь")
    func noProgressStopsTheLoop() {
        if case .askUser(let reason) = AnswerQualityGate.decision(
            verdict: lowVerdict, planComplete: false, noStopOrdered: true, previousScore: 87) {
            #expect(reason.contains("87 → 87"))
        } else {
            Issue.record("повтор без роста оценки должен останавливать цикл")
        }
        if case .continueTurn = AnswerQualityGate.decision(
            verdict: lowVerdict, planComplete: false, noStopOrdered: true, previousScore: 70) {} else {
            Issue.record("рост оценки — продолжаем")
        }
    }

    @Test("Служебные продолжения не считаются запросом пользователя")
    func automaticContinuationIsRecognized() {
        let feedback = AnswerQualityGate.continueFeedback(verdict: lowVerdict)
        #expect(AnswerQualityGate.isAutomaticContinuation(feedback))
        #expect(AnswerQualityGate.isAutomaticContinuation(
            GoalVerificationPromptBuilder.continuationMessage(language: .russian)))
        #expect(!AnswerQualityGate.isAutomaticContinuation("почини загрузку пользователя"))
    }

    @Test("Критерии приёмки уходят ревьюеру")
    func reviewerPromptCarriesAcceptance() {
        let messages = AnswerQualityGate.verdictPrompt(
            request: "запрос", answer: "ответ", planText: "",
            acceptance: ["тест на баг падает до и проходит после"])
        #expect(messages.last?.content.contains("- тест на баг падает до и проходит после") == true)
    }

    @Test("Критерии приёмки читаются из аудита пака")
    func acceptanceCriteriaFromAudit() {
        let audit = "## Системная инструкция\nx\n\n## Критерии приёмки\n- первый\n- второй\n\n## Запрос\n- не критерий"
        #expect(TurnContextCompiler.acceptanceCriteria(inAudit: audit) == ["первый", "второй"])
        #expect(TurnContextCompiler.acceptanceCriteria(inAudit: "## Запрос\nx").isEmpty)
    }

    @Test("Без приказа авто-продолжения нет — оценка показывается, ход завершается")
    func noAutoContinueWithoutOrder() {
        if case .accept = AnswerQualityGate.decision(
            verdict: lowVerdict, planComplete: false, noStopOrdered: false) {} else {
            Issue.record("без приказа гейт не должен продолжать сам")
        }
    }

    @Test("Критическая необходимость пользователя перебивает авто-продолжение")
    func userInterventionStopsTheLoop() {
        let verdict = QualityGateVerdict(
            score: 40, findings: [], missing: ["нет доступов"],
            requiresUser: true, reason: "нужны креденшелы")
        if case .askUser = AnswerQualityGate.decision(
            verdict: verdict, planComplete: false, noStopOrdered: true) {} else {
            Issue.record("requiresUser должен останавливать цикл")
        }
    }

    // MARK: - Runner

    @Test("Раннер гонит вердикт через внутреннюю модель и решает")
    func runnerEvaluatesWithCompletion() async throws {
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "почини план",
            answer: "готово, всё сделано",
            planItems: openPlan,
            noStopOrdered: true
        ) { _ in lowVerdictJSON }
        #expect(outcome.verdict?.score == 87)
        guard case .continueTurn = outcome.decision else {
            Issue.record("ожидалось авто-продолжение")
            return
        }
    }

    @Test("Промпт ревьюера содержит запрос, ответ и план")
    func reviewerPromptCarriesEverything() {
        let messages = AnswerQualityGate.verdictPrompt(
            request: "запрос пользователя",
            answer: "ответ модели",
            planText: "[done] T1: готово\n[running] T2: работа"
        )
        #expect(messages.first?.role == "system")
        #expect(messages.last?.content.contains("запрос пользователя") == true)
        #expect(messages.last?.content.contains("ответ модели") == true)
        #expect(messages.last?.content.contains("[running] T2") == true)
    }

    @Test("Нет внутренней модели или мусорный ответ — гейт честно пропускается")
    func runnerSkipsHonestlyWhenModelUnavailable() async {
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "запрос", answer: "ответ", planItems: openPlan,
            noStopOrdered: true
        ) { _ in throw InternalModelRunner.NoModelError() }
        #expect(outcome.verdict == nil)
        guard case .accept = outcome.decision else {
            Issue.record("пропуск должен быть решением accept с причиной")
            return
        }
    }

    @Test("Раннер повторяет локальную модель до пригодного вердикта (owner 2026-12-11)")
    func runnerRetriesUntilModelAnswers() async {
        let counter = CallCounter()
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "запрос", answer: "ответ", planItems: openPlan,
            noStopOrdered: true, retries: InternalReviewRetries(sleep: { _ in })
        ) { _ in
            await counter.bump()
            if await counter.value < 4 {
                throw NSError(domain: "test", code: 1)
            }
            return self.lowVerdictJSON
        }
        #expect(await counter.value == 4)
        #expect(outcome.verdict?.score == 87)
        #expect(!outcome.localModelUnavailable)
    }

    @Test("20 отказов 503 не расходуют попытки разбора и не оставляют гейт без статуса")
    func reviewSurvivesTwentyOutages() async {
        var notices: [RetryNotice] = []
        let retries = InternalReviewRetries(sleep: { seconds in
            #expect(seconds > 0 && seconds <= 5)
        }, onStatus: { notices.append($0) })
        var prompts: [String] = []
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "запрос", answer: "ответ", planItems: openPlan,
            noStopOrdered: true, retries: retries
        ) { messages in
            prompts.append(messages.first?.content ?? "")
            switch prompts.count {
            case 1...20: throw DirectChatError.http(status: 503, body: "overloaded")
            case 21...29: return "не JSON"
            default: return lowVerdictJSON
            }
        }
        #expect(outcome.verdict?.score == 87)
        #expect(!outcome.localModelUnavailable)
        #expect(prompts.count == 30)
        #expect(Set(prompts.prefix(21)).count == 1)
        #expect(Set(prompts.suffix(9)).count == 1)
        #expect(prompts.last != prompts.first)
        #expect(prompts.last?.contains("valid JSON") == true)
        let waits = notices.filter { !$0.isCountdown }
        #expect(waits.map(\.nextAttempt) == Array(2...21))
        #expect(waits.allSatisfy { $0.delaySeconds <= 300 })
        #expect(notices.contains { $0.isCountdown })
    }

    @Test("10 пустых ответов локальной модели — честный флаг недоступности, не оценка")
    func runnerExhaustsTenAttemptsOnEmpty() async {
        let counter = CallCounter()
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "запрос", answer: "ответ", planItems: openPlan,
            noStopOrdered: true
        ) { _ in
            await counter.bump()
            return ""
        }
        #expect(await counter.value == 10)
        #expect(outcome.verdict == nil)
        #expect(outcome.localModelUnavailable)
    }

    @Test("отмена вызывающего прерывает повторы внутренней модели (F-LLM-12)")
    func retriesStopOnCancellation() async {
        let counter = CallCounter()
        let task = Task {
            await AnswerQualityGateRunner.evaluate(
                request: "запрос", answer: "ответ", planItems: openPlan,
                noStopOrdered: true
            ) { _ in
                await counter.bump()
                try? await Task.sleep(nanoseconds: 200_000_000)
                throw NSError(domain: "test", code: 1)
            }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let outcome = await task.value
        #expect(await counter.value == 1)
        #expect(outcome.localModelUnavailable)
    }

    @Test("Агрегация работы за всю сессию: новейшие ходы в бюджете, порядок сохранён")
    func aggregateWorkKeepsNewestWithinCap() {
        let turns: [(answer: String, evidence: String, alreadyDone: String)] = (0..<5).map { index in
            (answer: String(repeating: "a\(index)", count: 140),
             evidence: "e\(index) ok",
             alreadyDone: "d\(index)")
        }
        let aggregated = AnswerQualityGate.aggregateWork(turns: turns, cap: 1000)
        // answerCap = 600: целиком помещаются два новейших хода (280+1+280).
        #expect(aggregated.answer.contains("a4a4a4"))
        #expect(aggregated.answer.contains("a3a3a3"))
        #expect(!aggregated.answer.contains("a2a2a2"))
        let olderIndex = aggregated.answer.range(of: "a3a3a3")?.lowerBound
        let newerIndex = aggregated.answer.range(of: "a4a4a4")?.lowerBound
        if let olderIndex, let newerIndex {
            #expect(olderIndex < newerIndex)
        } else {
            Issue.record("агрегат должен содержать оба новейших хода")
        }
        #expect(aggregated.evidence.contains("e4 ok"))
    }

    @Test("Огромный новейший ход обрезается под бюджет, а не отбрасывается целиком")
    func aggregateWorkTruncatesOversizedNewest() {
        let aggregated = AnswerQualityGate.aggregateWork(
            turns: [(answer: String(repeating: "z", count: 5000), evidence: "", alreadyDone: "")],
            cap: 1000)
        #expect(aggregated.answer.hasPrefix("zzzz"))
        #expect(aggregated.answer.count <= 700)
    }

    @Test("Вызывающий пишет в чат об ошибке локальной модели (owner 2026-12-11)")
    func callerReportsLocalModelError() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+QualityGate.swift")
        let observation = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/ChatPanelView+QualityGateObservation.swift"
        )
        #expect(source.contains("localModelUnavailable"))
        #expect(source.contains("legacyQualityReviewObservation("))
        #expect(observation.contains("AnswerQualityGate.aggregateWork("))
    }

    @Test("Выполненный план — анализ не запускается вообще")
    func runnerSkipsWhenPlanComplete() async {
        var called = false
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: "запрос", answer: "ответ", planItems: closedPlan,
            noStopOrdered: true
        ) { _ in
            called = true
            return lowVerdictJSON
        }
        #expect(!called, "готовый план не должен тратить вызов модели")
        #expect(outcome.verdict == nil)
    }

    @Test("Видимая запись о вердикте содержит оценку и решение")
    func visibleNote() throws {
        let verdict = lowVerdict
        let note = AnswerQualityGate.note(
            for: verdict,
            decision: .continueTurn(feedback: "…"))
        #expect(note.contains("87"))
        #expect(note.contains("адвокат дьявола"))
    }
}
