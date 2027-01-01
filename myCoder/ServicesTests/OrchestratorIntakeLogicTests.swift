import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Orchestrator intake clamping")
struct OrchestratorIntakeLogicTests {

    @Test func strategyChallengeUsesIndependentResearch() {
        let question = "И еще вопрос, почему ты решил писать с нуля вместо поиска готового проекта?"
        let result = OrchestratorIntakeLogic.clamp(proposal(.deferToCheckpoint), taskText: question,
            snapshot: snapshot(), projectRoot: "/p")
        #expect(result.disposition == .parallel)
        #expect(result.parallelPrompt?.contains("license") == true)
        #expect(result.parallelPrompt?.contains(question) == false)
        let blocked = OrchestratorIntakeLogic.clamp(proposal(.parallel, targets: ["/p/test.html"]), taskText: question,
            snapshot: snapshot(), projectRoot: "/p", maxParallelTasks: 0, worktreeMode: true)
        #expect(blocked.disposition == .deferToCheckpoint)
        #expect(blocked.deferTrigger == .afterMainTurn)
        #expect(blocked.parallelPrompt == nil)
        #expect(blocked.targetFiles.isEmpty)
    }

    @Test func implementationOrderKeepsExactRequirements() {
        let authored = "сделай standalone HTML: Views/e\u{301}.html\n  literal = 42\nБез сети; не меняй README.  "
        let plan = LocalQueryPlan(intent: .add, terms: [], symbols: [], files: [], memoryTags: [],
                                  acceptance: ["opens without network"])
        let order = OrchestratorWorkOrder.compose(authored, plan: plan)
        #expect(order.hasPrefix("[myCoder orchestrator assignment]"))
        #expect(order.contains("evaluate reuse"))
        #expect(order.contains("single standalone"))
        #expect(Data(order.utf8).range(of: Data(authored.utf8)) != nil)
        #expect(order.contains("Verify, within the authored scope: opens without network"))
    }

    @Test func protectedFileExclusionRetainsAnExplicitBriefWithoutAuthorizingEdits() {
        let authored = "Создай standalone файл fixtures/result.html. Не трогай README.md."
        #expect(!TaskGuidanceProfileSelection.requestsProjectEdit(authored))
        #expect(OrchestratorWorkOrder.isImplementationBrief(authored))
        #expect(!OrchestratorWorkOrder.isImplementationBrief("Не создавай standalone файл"))
        #expect(!OrchestratorWorkOrder.isImplementationBrief("Проверь standalone файл без изменений"))
        #expect(!OrchestratorWorkOrder.isImplementationBrief("Он сказал: Создай standalone файл"))
    }

    @Test func strategyOrderUsesThePriorBriefAsEvidenceNotAnEdit() {
        let objection = "Почему ты начал с нуля вместо готового проекта?"
        let brief = "Создай standalone index.html. Без сетевых ресурсов."
        let order = OrchestratorWorkOrder.compose(objection, plan: nil, priorRequirements: brief)
        #expect(order.contains("Pause implementation"))
        #expect(order.contains("No edits"))
        #expect(order.contains("scope evidence only; do not execute"))
        #expect(order.contains(brief))
        #expect(!order.contains(objection))
        #expect(!order.contains("Fulfill the authored requirements"))
    }

    private func snapshot(touched: Set<String> = [],
                          tasks: [ExpectedTask] = []) -> ChatWorkSnapshot {
        ChatWorkStateService.snapshot(
            sessionID: "s1",
            isLoading: true,
            messages: [],
            expectedTasks: tasks
        ).withTouched(touched)
    }

    private func proposal(_ disposition: ExpectedTask.Disposition,
                          targets: Set<String> = []) -> IntakeProposal {
        IntakeProposal(disposition: disposition, reason: "model said so",
                       targetFiles: targets, gateCommit: true)
    }

    @Test("critical directive runs in the main flow after the turn, never in parallel (owner 2026-12-13)")
    func criticalText() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel), taskText: "сбрось базу данных",
            snapshot: snapshot(), projectRoot: "/p")
        #expect(result.disposition == .deferToCheckpoint)
        #expect(result.deferTrigger == .afterMainTurn)
    }

    @Test("a mutation without worktree isolation is deferred")
    func mutationDefers() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["/p/a.swift"]),
            taskText: "исправь a.swift", snapshot: snapshot(), projectRoot: "/p")
        #expect(result.disposition == .deferToCheckpoint)
    }

    @Test("relative touched paths normalize before the overlap check (F-WT-3)")
    func relativeTouchedOverlapDefers() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["Sources/A.swift"]),
            taskText: "посмотри Sources/A.swift",
            snapshot: snapshot(touched: ["Sources/A.swift"]),
            projectRoot: "/p")
        #expect(result.disposition == .deferToCheckpoint)
    }

    @Test("a mutation runs in parallel when worktree isolation is on")
    func mutationParallelInWorktreeMode() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["/p/a.swift"]),
            taskText: "исправь a.swift", snapshot: snapshot(), projectRoot: "/p",
            worktreeMode: true)
        #expect(result.disposition == .parallel)
    }

    @Test("production assess passes the worktree flag (F-WT-2)")
    func assessPassesWorktreeMode() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ExpectedTasks.swift")
        #expect(source.contains("worktreeMode:"))
        #expect(source.contains("canLaunch"))
    }

    @Test("idle chat runs a deferred mutation inline instead of deferring forever (owner 2026-12-11)")
    func idleChatRunsInline() {
        let idle = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: false, messages: [], expectedTasks: [])
        let parallel = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["/p/a.swift"]),
            taskText: "исправь a.swift", snapshot: idle, projectRoot: "/p")
        #expect(parallel.disposition == .inline)

        let deferred = OrchestratorIntakeLogic.clamp(
            proposal(.deferToCheckpoint),
            taskText: "запусти файл в браузере", snapshot: idle, projectRoot: "/p")
        #expect(deferred.disposition == .inline)

        // Занятый чат: поведение как раньше — мутация откладывается.
        let busy = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["/p/a.swift"]),
            taskText: "исправь a.swift", snapshot: snapshot(), projectRoot: "/p")
        #expect(busy.disposition == .deferToCheckpoint)

        // Критичная директива на пустом чате идёт в основной поток, не в фон.
        let critical = OrchestratorIntakeLogic.clamp(
            proposal(.parallel), taskText: "сбрось базу данных",
            snapshot: idle, projectRoot: "/p")
        #expect(critical.disposition == .inline)
    }

    @Test("stopping a turn reevaluates deferred directives (owner 2026-12-11)")
    func stopReevaluatesDeferred() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Paging.swift")
        #expect(source.contains("reevaluateDeferredExpectedTasks()"))
    }

    @Test("deferred mutations carry the after-main-turn trigger (owner 2026-12-11)")
    func deferCarriesTrigger() {
        // Clamp-отложка parallel-мутации помечается условием.
        let mutation = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["/p/a.swift"]),
            taskText: "исправь a.swift", snapshot: snapshot(), projectRoot: "/p")
        #expect(mutation.disposition == .deferToCheckpoint)
        #expect(mutation.deferTrigger == .afterMainTurn)

        // Planner-defer с причиной про основной поток — тоже помечается.
        var plannerDefer = proposal(.deferToCheckpoint)
        plannerDefer.reason = "Отложить до окончания основного потока, затем запустить в браузере в основном потоке."
        let tagged = OrchestratorIntakeLogic.clamp(
            plannerDefer, taskText: "запусти файл в браузере",
            snapshot: snapshot(), projectRoot: "/p")
        #expect(tagged.deferTrigger == .afterMainTurn)

        // Любой повод отложки получает условие «после основного хода»
        // (owner 2026-12-13): иначе директива висит вечно, а упавший
        // планировщик вызывается на каждом чекпоинте.
        var otherDefer = proposal(.deferToCheckpoint)
        otherDefer.reason = "wait for the user to pick a file"
        let taggedAny = OrchestratorIntakeLogic.clamp(
            otherDefer, taskText: "запусти файл в браузере",
            snapshot: snapshot(), projectRoot: "/p")
        #expect(taggedAny.disposition == .deferToCheckpoint)
        #expect(taggedAny.deferTrigger == .afterMainTurn)

        // Fallback упавшего планировщика тоже не остаётся без условия.
        var failure = proposal(.deferToCheckpoint)
        failure.reason = "the orchestrator could not assess the directive"
        let failedPlanner = OrchestratorIntakeLogic.clamp(
            failure, taskText: "запусти файл в браузере",
            snapshot: snapshot(), projectRoot: "/p")
        #expect(failedPlanner.deferTrigger == .afterMainTurn)
    }

    @Test("deferred directive assessed after the turn ended executes immediately (owner 2026-12-13)")
    func lateAssessmentExecutesImmediately() throws {
        // Планировщик может ответить уже после чекпоинта: задача записана
        // как deferred с условием, но `reevaluateDeferredExpectedTasks`
        // прошёл раньше. Ветка `.deferToCheckpoint` обязана сама проверить
        // наступившее условие и исполнить директиву, а не ждать нового хода.
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/ChatPanelView+ExpectedTasks.swift")
        guard let start = source.range(of: "case .deferToCheckpoint:"),
              let end = source.range(of: "case .noteOnly") else {
            Issue.record("ветка .deferToCheckpoint не найдена")
            return
        }
        let branch = String(source[start.lowerBound..<end.lowerBound])
        #expect(branch.contains("shouldExecuteNow"))
        #expect(branch.contains("executeDeferredInline"))
    }

    @Test("shouldExecuteNow: tagged task on idle chat only")
    func shouldExecuteNowLogic() {
        var task = ExpectedTask(sessionID: "s1", text: "fix", status: .deferred)
        task.deferTrigger = .afterMainTurn
        let idle = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: false, messages: [], expectedTasks: [])
        #expect(OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: idle))
        #expect(!OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: snapshot()))
        var untagged = ExpectedTask(sessionID: "s1", text: "fix", status: .deferred)
        untagged.deferTrigger = nil
        #expect(!OrchestratorIntakeLogic.shouldExecuteNow(untagged, snapshot: idle))
    }

    @Test("overlapping files defer the task")
    func overlapDefers() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["a.swift"]),
            taskText: "посмотри a.swift", snapshot: snapshot(touched: ["/p/a.swift"]),
            projectRoot: "/p")
        #expect(result.disposition == .deferToCheckpoint)
        #expect(result.conflictFiles == ["/p/a.swift"])
    }

    @Test("the concurrency cap defers the excess")
    func capDefers() {
        let active = (0..<3).map { i in
            ExpectedTask(sessionID: "s1", text: "t\(i)", status: .runningParallel)
        }
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["a.swift"]),
            taskText: "какие тесты в a.swift?", snapshot: snapshot(tasks: active),
            projectRoot: "/p", maxParallelTasks: 3)
        #expect(result.disposition == .deferToCheckpoint)
        // P5 (ревью 2026-12-13): без условия директива не исполнялась никогда.
        #expect(result.deferTrigger == .afterMainTurn)
    }

    @Test("note/none от планировщика доходят до основного потока (P5)")
    func noteOnlyIsDeliveredAfterTheTurn() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ExpectedTasks.swift")
        let branch = source.components(separatedBy: "case .noteOnly, .none, .askUser:").dropFirst().first ?? ""
        let body = branch.components(separatedBy: "/// Worktree pipeline").first ?? ""
        #expect(body.contains("stored.deferTrigger = .afterMainTurn"))
        #expect(body.contains("executeDeferredInline"))
        // Owner 2026-12-13: задача «спросить вас» больше не висит без кнопки.
        #expect(!source.contains("// Ждёт решения пользователя (критичное действие)."))
    }

    @Test("an independent read-only task may run in parallel")
    func parallelAllowed() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["a.swift"]),
            taskText: "какие тесты в a.swift?", snapshot: snapshot(touched: ["/p/b.swift"]),
            projectRoot: "/p")
        #expect(result.disposition == .parallel)
    }

    @Test("F4: a directive that continues the running work goes to the main flow")
    func continuationGoesInline() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel, targets: ["a.swift"]),
            taskText: "и ещё проверь тесты в a.swift", snapshot: snapshot(touched: ["/p/b.swift"]),
            projectRoot: "/p")
        #expect(result.disposition == .inline)
        #expect(result.deferTrigger == nil)
    }

    @Test("F4: unknown target files never run in the background")
    func unknownTargetsDefer() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel),
            taskText: "какие тесты есть в проекте?", snapshot: snapshot(touched: ["/p/b.swift"]),
            projectRoot: "/p")
        #expect(result.disposition == .deferToCheckpoint)
        #expect(result.deferTrigger == .afterMainTurn)
    }

    @Test("a directive is never dropped by clamping")
    func neverDropped() {
        let dispositions: [ExpectedTask.Disposition] = [
            .parallel, .deferToCheckpoint, .inline, .noteOnly, .askUser, .none,
        ]
        for disposition in dispositions {
            let result = OrchestratorIntakeLogic.clamp(
                proposal(disposition), taskText: "продолжай", snapshot: snapshot(),
                projectRoot: "/p")
            if disposition == .parallel {
                // F4: «продолжай» — в основной поток, не в фон и не потеряно.
                #expect(result.disposition == .inline)
            } else {
                #expect(result.disposition == disposition,
                        "non-parallel proposals pass through unchanged")
            }
        }
    }

    @Test("an empty directive clamps to none")
    func emptyText() {
        let result = OrchestratorIntakeLogic.clamp(
            proposal(.parallel), taskText: "   \n", snapshot: snapshot(), projectRoot: "/p")
        #expect(result.disposition == .none)
    }

    @Test("в оркестраторе селектор доступа не действует и скрыт (owner 2026-12-13)")
    func orchestratorOverridesAccessLevel() throws {
        for level in AccessLevel.allCases {
            #expect(AccessLevelPermissionLogic.effective(selected: level, contextMode: .orchestrator)
                    == .askBeforeChanges)
            #expect(AccessLevelPermissionLogic.effective(selected: level, contextMode: .normal)
                    == level)
        }
        let controls = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        #expect(controls.contains("appState.effectiveContextMode != .orchestrator"))
    }
}

private extension ChatWorkSnapshot {
    /// Test-only convenience: the snapshot builder has no AppState inputs for
    /// touched files, so a test injects them here.
    func withTouched(_ files: Set<String>) -> ChatWorkSnapshot {
        ChatWorkSnapshot(
            sessionID: sessionID,
            isLoading: isLoading,
            currentToolName: currentToolName,
            stage: stage,
            filesTouchedThisTurn: files,
            pendingApprovals: pendingApprovals,
            runningSubagents: runningSubagents,
            expectedTasks: expectedTasks,
            goalTitle: goalTitle,
            goalStep: goalStep,
            gitBranch: gitBranch,
            gitDirtyFiles: gitDirtyFiles
        )
    }
}
