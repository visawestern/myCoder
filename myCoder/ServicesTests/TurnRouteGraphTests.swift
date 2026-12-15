import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Покрытие TurnRouteGraph / TurnRouteRunner / ReviewResponseParser /
/// TurnRoutePrompts / ModelRouteJournalStore + ModelRouting (ModelRole,
/// ModelAssignment, ModelRoutingConfiguration, ModelRouteResolver,
/// ModelRoutingStore) — включая крайние случаи и падающие ветки.
@MainActor
@Suite("Turn route graph — построение, исполнение, ревью-циклы, журнал, роутинг")
struct TurnRouteGraphTests {

    private enum TurnRouteTestError: Error {
        case failure
    }

    private func assignment(provider: String = "p1", model: String = "m1") -> ModelAssignment {
        ModelAssignment(providerID: provider, modelID: model)
    }

    private func config(assignments: [ModelRole: ModelAssignment] = [:]) -> ModelRoutingConfiguration {
        ModelRoutingConfiguration(mode: .perRole, assignments: assignments)
    }

    private func makeRunner(
        graph: TurnRouteGraph,
        assignments: [ModelRole: ModelAssignment] = [:]
    ) -> TurnRouteRunner {
        var cfg = ModelRoutingConfiguration(mode: .perRole, assignments: assignments)
        if cfg.assignments.isEmpty {
            cfg = ModelRoutingConfiguration(mode: .single)
        }
        return TurnRouteRunner(configuration: cfg, primary: assignment(), graph: graph)
    }

    @Sendable nonisolated private static func performOk(role: ModelRole, _ a: ModelAssignment, _ input: String) async throws -> ModelRoleResult {
        ModelRoleResult(text: "result-for-\(role.rawValue)")
    }

    // MARK: - TurnRouteGraph.build

    @Test("build: plan без картинок — планирование+финал")
    func buildPlanNoImages() {
        let g = TurnRouteGraph.build(agentMode: .plan)
        #expect(g.initialRoles == [.planning, .finalResponse])
        #expect(!g.requiresVisionFallback)
        #expect(g.maxReviewCycles == 2)
    }

    @Test("build: compose без картинок — dispatch+execution+финал")
    func buildComposeNoImages() {
        let g = TurnRouteGraph.build(agentMode: .compose)
        #expect(g.initialRoles == [.dispatch, .execution, .finalResponse])
    }

    @Test("build: build без картинок — полная цепочка")
    func buildBuildNoImages() {
        let g = TurnRouteGraph.build(agentMode: .build)
        #expect(g.initialRoles == [.dispatch, .planning, .research, .execution, .review, .finalResponse])
    }

    @Test("build: картинки и модель без vision → vision-роль в начало")
    func buildImagesNeedsVision() {
        let g = TurnRouteGraph.build(agentMode: .build, hasImages: true, mainSupportsVision: false)
        #expect(g.requiresVisionFallback)
        #expect(g.initialRoles.first == .vision)
    }

    @Test("build: картинки и модель с vision → без vision-роли")
    func buildImagesSupportsVision() {
        let g = TurnRouteGraph.build(agentMode: .build, hasImages: true, mainSupportsVision: true)
        #expect(!g.requiresVisionFallback)
        #expect(!g.initialRoles.contains(.vision))
    }

    @Test("build: картинки и неизвестная vision → без fallback (не гадаем)")
    func buildImagesUnknownVision() {
        let g = TurnRouteGraph.build(agentMode: .build, hasImages: true, mainSupportsVision: nil)
        #expect(!g.requiresVisionFallback)
        #expect(!g.initialRoles.contains(.vision))
    }

    @Test("build: maxReviewCycles передаётся")
    func buildMaxCycles() {
        let g = TurnRouteGraph.build(agentMode: .build, maxReviewCycles: 5)
        #expect(g.maxReviewCycles == 5)
    }

    @Test("chainPreview — имена ролей через стрелку")
    func chainPreviewJoins() {
        let g = TurnRouteGraph.build(agentMode: .plan)
        #expect(g.chainPreview == "Planning → Final response")
    }

    // MARK: - TurnRouteRunner.runCollecting

    @Test("runCollecting: успешный build-прогон завершается completed с finalText")
    func runCollectingSuccess() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .plan))
        let outcome = await runner.runCollecting(
            sessionID: "s1", request: "build x", perform: Self.performOk)
        #expect(outcome.error == nil)
        #expect(outcome.report.outcome == .completed)
        #expect(outcome.report.finalText == "result-for-finalResponse")
        #expect(outcome.report.entries.map(\.role) == [.planning, .finalResponse])
        #expect(outcome.report.entries.allSatisfy { $0.isCompleted })
        #expect(outcome.report.usedProviderIDs == ["p1"])
    }

    @Test("run: бросает ошибку, когда прогон упал")
    func runThrowsOnFailure() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .build))
        let perform: TurnRouteRunner.Perform = { @Sendable role, _, _ in
            if role == .execution { throw TurnRouteTestError.failure }
            return ModelRoleResult(text: "ok")
        }
        do {
            _ = try await runner.run(sessionID: nil, request: "r", perform: perform)
            Issue.record("ожидали throw, но run вернулся")
        } catch is TurnRouteTestError {
            // ожидаемая ошибка
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    @Test("runCollecting: ошибка исполнения → failed, журнал содержит узел с error")
    func runCollectingFailureJournals() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .compose))
        let perform: TurnRouteRunner.Perform = { @Sendable role, _, _ in
            if role == .execution { throw TurnRouteTestError.failure }
            return ModelRoleResult(text: "ok")
        }
        let outcome = await runner.runCollecting(
            sessionID: "s2", request: "r", perform: perform)
        #expect(outcome.error != nil)
        let outcomeValue = outcome.report.outcome
        #expect(outcomeValue == .failed)
        #expect(outcome.report.finalText == nil)
        let failed = outcome.report.entries.last
        #expect(failed?.role == .execution)
        #expect(failed?.error != nil)
    }

    @Test("runCollecting: ревью без замечаний → completed без correction")
    func reviewCleanCompletes() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .build))
        let calls = SendableBox<[ModelRole]>([])
        let perform: TurnRouteRunner.Perform = { @Sendable role, _, _ in
            calls.mutate { $0.append(role) }
            if role == .review { return ModelRoleResult(text: #"{"issues":[],"complete":true}"#) }
            return ModelRoleResult(text: "ok")
        }
        let outcome = await runner.runCollecting(sessionID: nil, request: "r", perform: perform)
        #expect(outcome.report.outcome == .completed)
        #expect(!calls.value.contains(.correction))
    }

    @Test("runCollecting: ревью с замечаниями → correction, затем финал")
    func reviewIssuesTriggerCorrection() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .build))
        let reviewCalls = SendableBox(0)
        let perform: TurnRouteRunner.Perform = { @Sendable role, _, _ in
            if role == .review {
                let n = reviewCalls.update { $0 += 1; return $0 }
                if n == 1 { return ModelRoleResult(text: #"{"issues":["fix naming"]}"#) }
                return ModelRoleResult(text: #"{"issues":[],"complete":true}"#)
            }
            return ModelRoleResult(text: "ok")
        }
        let outcome = await runner.runCollecting(sessionID: nil, request: "r", perform: perform)
        #expect(outcome.report.outcome == .completed)
        #expect(reviewCalls.value == 2)
        #expect(outcome.report.entries.map(\.role).contains(.correction))
    }

    @Test("runCollecting: ревью всегда находит замечания → reviewLimitReached")
    func reviewLimitReached() async {
        let runner = makeRunner(
            graph: TurnRouteGraph.build(agentMode: .build, maxReviewCycles: 2))
        let reviewCalls = SendableBox(0)
        let perform: TurnRouteRunner.Perform = { @Sendable role, _, _ in
            if role == .review {
                reviewCalls.mutate { $0 += 1 }
                return ModelRoleResult(text: #"{"issues":["always"]}"#)
            }
            return ModelRoleResult(text: "ok")
        }
        let outcome = await runner.runCollecting(sessionID: nil, request: "r", perform: perform)
        let outcomeValue = outcome.report.outcome
        #expect(outcomeValue == .reviewLimitReached)
        #expect(reviewCalls.value == 2, "ровно maxReviewCycles ревью-прогонов")
        #expect(outcome.report.finalText == nil)
    }

    @Test("runCollecting: отсутствующий assignment для роли → failed + журнал")
    func missingAssignmentFails() async {
        let runner = TurnRouteRunner(
            configuration: ModelRoutingConfiguration(mode: .perRole, assignments: [:]),
            primary: ModelAssignment(providerID: "", modelID: ""),
            graph: TurnRouteGraph.build(agentMode: .plan)
        )
        let outcome = await runner.runCollecting(sessionID: nil, request: "r", perform: Self.performOk)
        #expect(outcome.error != nil)
        let outcomeValue = outcome.report.outcome
        #expect(outcomeValue == .failed)
    }

    @Test("runCollecting: отмена роли → failed")
    func cancelledRoleFails() async {
        let runner = makeRunner(graph: TurnRouteGraph.build(agentMode: .plan))
        let perform: TurnRouteRunner.Perform = { @Sendable _, _, _ in
            throw CancellationError()
        }
        let outcome = await runner.runCollecting(sessionID: nil, request: "r", perform: perform)
        #expect(outcome.error != nil)
        let outcomeValue = outcome.report.outcome
        #expect(outcomeValue == .failed)
    }

    // MARK: - ReviewResponseParser

    @Test("issues: валидный JSON с замечаниями")
    func issuesParsesList() {
        #expect(ReviewResponseParser.issues(from: #"{"issues":["a","b"]}"#) == ["a", "b"])
    }

    @Test("issues: пустой список → нет замечаний")
    func issuesEmptyList() {
        #expect(ReviewResponseParser.issues(from: #"{"issues":[]}"#).isEmpty)
    }

    @Test("issues: complete=true без issues → чисто")
    func issuesCompleteTrue() {
        #expect(ReviewResponseParser.issues(from: #"{"complete":true}"#).isEmpty)
    }

    @Test("issues: complete=false → замечание")
    func issuesCompleteFalse() {
        #expect(ReviewResponseParser.issues(from: #"{"complete":false}"#) == ["Review did not confirm completion"])
    }

    @Test("issues: невалидный JSON → одна ошибка парсинга")
    func issuesMalformed() {
        let issues = ReviewResponseParser.issues(from: "not json at all")
        #expect(issues.count == 1)
        #expect(issues[0].hasPrefix("Review response is not valid JSON"))
    }

    @Test("issues: пустой текст → «Review response is empty»")
    func issuesEmptyText() {
        #expect(ReviewResponseParser.issues(from: "  \n ") == ["Review response is empty"])
    }

    @Test("issues: замечания из пробелов отфильтровываются → ключ issues присутствует, пуст")
    func issuesWhitespaceFiltered() {
        // При наличии ключа `issues` возвращается именно он (после фильтра
        // пробелов) — даже если остался пустым.
        #expect(ReviewResponseParser.issues(from: #"{"issues":["  "],"complete":false}"#).isEmpty)
    }

    @Test("issues: JSON после прозы и с вложенными объектами")
    func issuesFindsNestedObject() {
        let text = "Think carefully, then: {\"issues\":[\"x\"],\"complete\":false, \"meta\":{\"a\":1}}"
        let issues = ReviewResponseParser.issues(from: text)
        #expect(issues == ["x"])
    }

    @Test("findingsText — нумерация")
    func findingsTextNumbered() {
        #expect(ReviewResponseParser.findingsText(["a", "b"]) == "1. a\n2. b")
        #expect(ReviewResponseParser.findingsText([]) == "")
    }

    // MARK: - TurnRoutePrompts.input

    @Test("input: роль без зависимостей содержит описание, запрос и правило")
    func inputDispatchNoDeps() {
        let prompt = TurnRoutePrompts.input(role: .dispatch, request: "do it", artifacts: [:])
        #expect(prompt.contains("Classifies the request"))
        #expect(prompt.contains("User request:\ndo it"))
        #expect(prompt.contains("Return only JSON"))
    }

    @Test("input: подставляет только наличие артефакты")
    func inputIncludesPresentArtifacts() {
        let prompt = TurnRoutePrompts.input(
            role: .execution,
            request: "r",
            artifacts: [.planning: " plan ", .research: "evidence"]
        )
        #expect(prompt.contains("Planning result:\nplan"))
        #expect(prompt.contains("Context research result:\nevidence"))
        #expect(!prompt.contains("Review result:"))
    }

    @Test("input: финальная роль собирает все артефакты")
    func inputFinalAggregates() {
        let prompt = TurnRoutePrompts.input(
            role: .finalResponse,
            request: "r",
            artifacts: [.execution: "done", .review: "clean"]
        )
        #expect(prompt.contains("Execution result:\ndone"))
        #expect(prompt.contains("Review result:\nclean"))
    }

    // MARK: - ModelRouteJournalStore

    @Test("журнал: append/entries/clear")
    func journalAppendEntriesClear() {
        let store = ModelRouteJournalStore(defaults: UserDefaults(suiteName: "route-journal-tests-\(UUID().uuidString)")!)
        var entry = TurnRouteJournalEntry(
            id: "e1", sessionID: "s1", role: .execution,
            assignment: assignment(), startedAt: Date(), finishedAt: nil,
            inputArtifacts: [], result: "ok", usage: nil, rawResponses: nil, error: nil)
        store.append(entry)
        #expect(store.entries(sessionID: "s1").count == 1)
        // Разные сессии изолированы.
        #expect(store.entries(sessionID: "s2").isEmpty)
        entry.sessionID = nil
        store.append(entry)
        #expect(store.entries(sessionID: "s1").count == 1, "без sessionID не сохраняется")
        store.clear(sessionID: "s1")
        #expect(store.entries(sessionID: "s1").isEmpty)
    }

    @Test("журнал: лимит 50 записей на сессию")
    func journalCapsAtFifty() {
        let store = ModelRouteJournalStore(defaults: UserDefaults(suiteName: "route-journal-tests-\(UUID().uuidString)")!)
        for i in 0..<60 {
            store.append(TurnRouteJournalEntry(
                id: "e\(i)", sessionID: "s1", role: .execution,
                assignment: assignment(), startedAt: Date(), finishedAt: nil,
                inputArtifacts: [], result: "ok", usage: nil, rawResponses: nil, error: nil))
        }
        let entries = store.entries(sessionID: "s1")
        #expect(entries.count == 50)
        #expect(entries.first?.id == "e10", "старые записи вытесняются")
    }

    // MARK: - ModelRouting

    @Test("ModelRole — id/displayName/roleDescription")
    func roleMetadata() {
        #expect(ModelRole.execution.id == "execution")
        #expect(ModelRole.execution.displayName == "Execution")
        #expect(ModelRole.finalResponse.roleDescription.contains("user-facing"))
        #expect(ModelRole.allCases.count == 10)
    }

    @Test("ModelAssignment — тримминг и isComplete")
    func assignmentTrims() {
        let a = ModelAssignment(providerID: "  p  ", modelID: " m ")
        #expect(a.providerID == "p")
        #expect(a.modelID == "m")
        #expect(a.isComplete)
        #expect(!ModelAssignment(providerID: "", modelID: "m").isComplete)
        #expect(!ModelAssignment(providerID: "p", modelID: "").isComplete)
    }

    @Test("ModelRoutingConfiguration — configuredRoleCount/changingMode")
    func configurationCountAndMode() {
        var cfg = ModelRoutingConfiguration(mode: .single)
        #expect(cfg.configuredRoleCount == 0)
        cfg.assignments[.execution] = assignment()
        cfg.assignments[.review] = ModelAssignment(providerID: "", modelID: "")
        #expect(cfg.configuredRoleCount == 1)
        let changed = cfg.changingMode(to: .perRole)
        #expect(changed.mode == .perRole)
        #expect(changed.assignments.count == 2, "роли не теряются при смене режима")
    }

    @Test("ModelRoutingError — человекочитаемые описания")
    func routingErrorDescriptions() {
        #expect(ModelRoutingError.missingAssignment(role: .execution).errorDescription?.contains("Execution") == true)
        #expect(ModelRoutingError.unavailableProvider(providerID: "p").errorDescription?.contains("p") == true)
        #expect(ModelRoutingError.unavailableModel(role: .review, modelID: "m").errorDescription?.contains("m") == true)
        #expect(ModelRoutingError.visionUnavailable.errorDescription?.contains("Vision") == true)
    }

    @Test("ModelRouteResolver — assignment в single и perRole")
    func resolverAssignment() {
        let primary = assignment(provider: "primary", model: "m")
        let single = ModelRouteResolver(configuration: ModelRoutingConfiguration(mode: .single), primary: primary)
        #expect(single.assignment(for: .execution)?.providerID == "primary")
        let perRole = ModelRouteResolver(
            configuration: ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: assignment(provider: "second", model: "m2")]),
            primary: primary)
        #expect(perRole.assignment(for: .execution)?.providerID == "second")
        #expect(perRole.assignment(for: .planning)?.providerID == "primary", "fallback на primary")
    }

    @Test("ModelRouteResolver — resolvedAssignments/usesMultipleProviders")
    func resolverMultipleProviders() {
        let primary = assignment(provider: "a", model: "m")
        let resolver = ModelRouteResolver(
            configuration: ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: assignment(provider: "b", model: "m")]),
            primary: primary)
        #expect(resolver.resolvedAssignments.count == 10)
        #expect(resolver.usesMultipleProviders)
        let single = ModelRouteResolver(configuration: ModelRoutingConfiguration(mode: .single), primary: primary)
        #expect(!single.usesMultipleProviders)
    }

    @Test("validatedAssignment — пустой assignment → ошибка, vision → отдельная ошибка")
    func validatedAssignmentErrors() {
        let resolver = ModelRouteResolver(
            configuration: ModelRoutingConfiguration(mode: .single),
            primary: ModelAssignment(providerID: "", modelID: ""))
        do {
            _ = try resolver.validatedAssignment(for: .execution)
            Issue.record("ожидали ошибку assignment")
        } catch is ModelRoutingError {
            // ожидаемая ошибка
        } catch {
            Issue.record("неожиданный тип: \(error)")
        }
        do {
            _ = try resolver.validatedAssignment(for: .vision)
            Issue.record("ожидали visionUnavailable")
        } catch is ModelRoutingError {
            // ожидаемая ошибка
        } catch {
            Issue.record("неожиданный тип: \(error)")
        }
    }

    @Test("validate — каталог: нет провайдера/модели")
    func validateCatalog() {
        let a = assignment(provider: "p", model: "m")
        do {
            _ = try ModelRouteResolver.validate(a, role: .planning, availableModels: [:])
            Issue.record("ожидали unavailableProvider")
        } catch is ModelRoutingError {
            // ожидаемая ошибка
        } catch {
            Issue.record("неожиданный тип: \(error)")
        }
        do {
            _ = try ModelRouteResolver.validate(a, role: .planning, availableModels: ["p": ["other"]])
            Issue.record("ожидали unavailableModel")
        } catch is ModelRoutingError {
            // ожидаемая ошибка
        } catch {
            Issue.record("неожиданный тип: \(error)")
        }
        // Валидно — не бросает.
        try? ModelRouteResolver.validate(a, role: .planning, availableModels: ["p": ["m"]])
    }

    @Test("ModelRoutingStore — проект/чат/очистка/изоляция")
    func routingStoreScopes() {
        let store = ModelRoutingStore(defaults: UserDefaults(suiteName: "routing-store-tests-\(UUID().uuidString)")!)
        let cfg = ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: assignment()])
        #expect(store.configuration(projectRoot: "/proj", sessionID: nil) == nil)
        store.saveProject(cfg, projectRoot: "/proj")
        #expect(store.configuration(projectRoot: "/proj", sessionID: nil) == cfg)
        #expect(store.projectConfiguration(projectRoot: "/proj") == cfg)
        #expect(store.chatConfiguration(sessionID: "c1") == nil)
        store.saveChat(cfg.changingMode(to: .single), sessionID: "c1")
        #expect(store.configuration(projectRoot: "/proj", sessionID: "c1")?.mode == .single)
        store.clearChat(sessionID: "c1")
        #expect(store.chatConfiguration(sessionID: "c1") == nil)
        #expect(store.configuration(projectRoot: "/proj", sessionID: "c1") == cfg, "после очистки — дефолт проекта")
        #expect(store.projectConfiguration(projectRoot: "") == nil)
        #expect(store.configuration(projectRoot: "", sessionID: nil) == nil)
    }
}
