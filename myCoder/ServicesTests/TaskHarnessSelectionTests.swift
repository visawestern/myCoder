import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("Task-shaped harness selection")
struct TaskHarnessSelectionTests {

    private let nativeRoute = SendRoute.mimoServe
    private let directRoute = SendRoute.openAICompatible(
        baseURL: "http://local", apiKey: nil, model: "model"
    )

    @Test("Fix получает строгий code harness без чужих доменных правил")
    func fixGetsStrictCodeHarnessOnly() {
        let decision = TaskInstructionCatalog.harness(
            message: "исправь ошибку сериализации"
        )

        #expect(decision.intent == .fix)
        #expect(decision.modules.contains(.codeChange))
        #expect(!decision.modules.contains(.interface))
        #expect(!decision.modules.contains(.media))
        #expect(!decision.modules.contains(.myCoderStorage))
        #expect(decision.tools.contains(.editFile))
        #expect(decision.tools.contains(.runCommand))

        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "исправь ошибку сериализации"
        )
        let lower = prompt.lowercased()
        #expect(lower.contains("active harness"))
        #expect(lower.contains("code work pipeline"))
        #expect(lower.contains("100% of the changed pure-logic branches"))
        #expect(lower.contains("atomic"))
        #expect(lower.contains("run the full test suite exactly once"))
        #expect(!lower.contains("user-interface pipeline"))
        #expect(!lower.contains("make an aquarium"))
        #expect(!lower.contains("single shared database"))
    }

    @Test("Explain получает read-only tools и не получает implementation workflow")
    func explainGetsReadOnlyAnalysisHarness() {
        let decision = TaskInstructionCatalog.harness(
            message: "объясни как работает компилятор контекста"
        )

        #expect(decision.intent == .explain)
        #expect(decision.tools.contains(.readFile))
        #expect(decision.tools.contains(.grep))
        #expect(decision.tools.contains(.codeSearch))
        #expect(!decision.tools.contains(.writeFile))
        #expect(!decision.tools.contains(.editFile))
        #expect(!decision.tools.contains(.runCommand))

        let prompt = TurnDelivery.systemInstruction(
            route: directRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "объясни как работает компилятор контекста"
        )
        let lower = prompt.lowercased()
        #expect(lower.contains("read-only analysis workflow"))
        #expect(lower.contains("file_path:line_number"))
        #expect(!lower.contains("code work pipeline"))
        #expect(!lower.contains("research phase"))
        #expect(!lower.contains("make an aquarium"))
        #expect(!lower.contains("single shared database"))
    }

    @Test("Research получает источники и web tools, но не write/run")
    func researchGetsEvidenceAndWebWithoutMutationTools() {
        let decision = TaskInstructionCatalog.harness(
            message: "исследуй архитектуру harness и сравни подходы"
        )

        #expect(decision.intent == .research)
        #expect(decision.modules.contains(.research))
        #expect(decision.modules.contains(.web))
        #expect(decision.tools.contains(.webSearch))
        #expect(decision.tools.contains(.webFetch))
        #expect(!decision.tools.contains(.writeFile))
        #expect(!decision.tools.contains(.editFile))
        #expect(!decision.tools.contains(.runCommand))
    }

    @Test("UI pipeline подключается только интерфейсной задаче")
    func interfaceModuleIsTaskScoped() {
        let plain = TaskInstructionCatalog.harness(message: "исправь расчёт суммы")
        let interface = TaskInstructionCatalog.harness(
            message: "измени экран настроек и кнопку экспорта"
        )

        #expect(!plain.modules.contains(.interface))
        #expect(interface.modules.contains(.interface))
        #expect(interface.modules.contains(.codeChange))
    }

    @Test("Media harness содержит референсы и browser, но не чужую БД")
    func mediaGetsDedicatedHarness() {
        let prompt = TurnDelivery.systemInstruction(
            route: directRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "создай 3D игру с аквариумом"
        )
        let lower = prompt.lowercased()

        #expect(lower.contains("reference images"))
        #expect(lower.contains("skip ready-made 3d objects"))
        #expect(lower.contains("browser_fetch"))
        #expect(!lower.contains("single shared database"))
    }

    @Test("Правило единой БД ограничено репозиторием myCoder")
    func myCoderStorageRuleIsRepositoryScoped() {
        let message = "добавь хранение истории в базу данных"
        let other = TaskInstructionCatalog.harness(message: message)
        let myCoder = TaskInstructionCatalog.harness(
            message: message, isMyCoderProject: true
        )

        #expect(!other.modules.contains(.myCoderStorage))
        #expect(myCoder.modules.contains(.myCoderStorage))
    }

    @Test("Planner задаёт intent и инструкции, а fallback остаётся строгим")
    func plannerAndFallbackHarness() {
        let plan = LocalQueryPlan(
            intent: .review, terms: [], symbols: [], files: [], memoryTags: [],
            instructions: ["Сначала проверь фактический call path."]
        )
        let result = LocalQueryPlanResult(
            plan: plan, status: .local(model: "internal"), dropped: []
        )
        let planned = TaskInstructionCatalog.harness(
            message: "продолжай", localPlan: result
        )
        #expect(planned.intent == .review)
        #expect(planned.instructions == plan.instructions)
        #expect(planned.source == .planner)

        let fallback = TaskInstructionCatalog.harness(message: "продолжай")
        #expect(fallback.modules.contains(.codeChange))
        #expect(fallback.modules.contains(.research))
        #expect(!fallback.tools.isEmpty)
    }

    @Test("Все транспорты получают одинаковый активный harness")
    func everyRouteReceivesSelectedHarness() {
        for route in [nativeRoute, directRoute, .web(configID: "cfg")] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build,
                message: "почини падающий тест отправки"
            )
            #expect(prompt.contains("# Active harness: fix"))
            #expect(prompt.contains(HarnessPromptQuality.codeDiscipline))
            #expect(prompt.contains(HarnessPromptQuality.targetedTestingWorkflow))
        }
    }

    @Test("System prompt самодостаточен без point context")
    func systemPromptDoesNotDependOnPreviousMessages() {
        let result = LocalQueryPlanResult(
            plan: LocalQueryPlan(
                intent: .fix, terms: [], symbols: [], files: [], memoryTags: [],
                instructions: ["Сначала воспроизведи ошибку точечным тестом."]
            ),
            status: .local(model: "internal"), dropped: []
        )
        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "PROJECT_RULE", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "исправь отправку", localPlan: result
        )

        #expect(prompt.contains("Сначала воспроизведи ошибку точечным тестом."))
        #expect(prompt.contains("PROJECT_RULE"))
        #expect(prompt.contains(HarnessPromptQuality.safetyGuardrail))
        #expect(prompt.contains(HarnessPromptQuality.codeDiscipline))
    }

    @Test("Task instructions не дублируются между system и context pack")
    func systemAndPackDeduplicateTaskInstructions() {
        let result = LocalQueryPlanResult(
            plan: LocalQueryPlan(
                intent: .fix, terms: [], symbols: [], files: [], memoryTags: [],
                instructions: ["Сначала воспроизведи ошибку точечным тестом."]
            ),
            status: .local(model: "internal"), dropped: []
        )
        let system = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "исправь отправку", localPlan: result
        )
        let pack = TurnContextCompiler.compile(
            message: "исправь отправку",
            board: ContextBoard(projectPath: "/project", entries: [], builtAt: .distantPast),
            projectRoot: "/project",
            localPlan: result,
            systemPrompt: system
        )
        let payload = pack.auditText
        let occurrences = payload.components(
            separatedBy: "Сначала воспроизведи ошибку точечным тестом."
        ).count - 1

        #expect(occurrences == 1)
        #expect(!pack.sections.contains { $0.title == "Инструкции задачи" })
    }

    @Test("Промпт не обещает несуществующую догрузку схем")
    func noFakeToolSchemaDiscoveryPromise() {
        let prompt = TurnDelivery.systemInstruction(
            route: directRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "объясни архитектуру"
        )
        #expect(!prompt.contains("schema follows"))
        #expect(!prompt.contains("Further tools available on request"))
    }

    // MARK: - Продолжение («продолжай»)

    @Test("«Продолжай» наследует форму предыдущего запроса: чтение остаётся чтением")
    func continuationKeepsReadOnlyShape() {
        let decision = TaskInstructionCatalog.harness(
            message: "продолжай",
            previousRequest: "объясни как работает отправка")
        #expect(decision.modules.contains(.analysis))
        #expect(!decision.changesCode)
        #expect(!decision.tools.contains(.editFile))
        #expect(!decision.tools.contains(.runCommand))
        #expect(decision.reason.contains("continuation of the previous request"))
    }

    @Test("«Продолжай» после правки остаётся широким ходом с правками")
    func continuationOfCodeTaskStaysBroad() {
        let decision = TaskInstructionCatalog.harness(
            message: "продолжай",
            previousRequest: "исправь ошибку сериализации")
        #expect(decision.changesCode)
        #expect(decision.modules.contains(.research))
        #expect(!decision.modules.contains(.media))
        #expect(decision.tools.contains(.editFile))
        // Продолжение многошаговой работы может закончиться коммитом.
        #expect(decision.tools.contains(.gitCommit))
    }

    @Test("«Продолжай» без прошлой задачи — общий harness; длинное сообщение — уже новая задача")
    func continuationWithoutTaskFallsBackToGeneral() {
        #expect(TaskInstructionCatalog.harness(message: "продолжай").isGeneral)
        #expect(TaskInstructionCatalog.harness(
            message: "продолжай", previousRequest: "спасибо, всё ясно").isGeneral)
        let long = "продолжай " + String(repeating: "и доработай вкладки ", count: 6)
        #expect(!TaskHarnessCues.isContinuation(long))
        #expect(TaskHarnessCues.isContinuation("ghjljk;fq"))
    }

    // MARK: - Смешанные запросы и маркер репозитория

    @Test("Смешанный запрос «объясни и почини» получает правила правок")
    func mixedRequestEscalatesToCodeChange() {
        let decision = TaskInstructionCatalog.harness(
            message: "объясни почему падает тест отправки и почини его")
        #expect(decision.intent == .explain)
        #expect(decision.changesCode)
        #expect(decision.tools.contains(.editFile))
        // «Как добавить» — не просьба добавлять: остаётся чтением.
        let howTo = TaskInstructionCatalog.harness(message: "объясни как добавить кнопку экспорта")
        #expect(!howTo.changesCode)
    }

    @Test("Правило единой базы включается по маркерам репозитория myCoder")
    func myCoderRepositoryIsDetectedByPackageMarkers() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-marker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!TaskInstructionCatalog.isMyCoderRepository(projectRoot: root.path))
        #expect(!TaskInstructionCatalog.isMyCoderRepository(projectRoot: ""))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("myCoder/Sources/Core"), withIntermediateDirectories: true)
        // Один Package.swift — ещё не myCoder.
        try "".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(!TaskInstructionCatalog.isMyCoderRepository(projectRoot: root.path))
        try "".write(to: root.appendingPathComponent("myCoder/Sources/Core/MyCoderPaths.swift"),
                    atomically: true, encoding: .utf8)
        #expect(TaskInstructionCatalog.isMyCoderRepository(projectRoot: root.path))
        // В репозитории myCoder ход с правками получает правило, чужой — нет.
        let fix = "исправь ошибку сериализации"
        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: root.path,
            isProject: true, agentMode: .build, message: fix)
        let lower = prompt.lowercased()
        #expect(lower.contains("single shared database"))
        let foreign = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: fix)
        #expect(!foreign.lowercased().contains("single shared database"))
    }

    @Test("Предыдущий запрос берётся из истории чата, а не текущее сообщение")
    func previousRequestSkipsCurrentText() {
        let turns = [
            ChatHistoryBuilder.Turn(role: "user", content: "исправь ошибку", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "готово", isFinished: true),
            ChatHistoryBuilder.Turn(role: "user", content: "продолжай", isFinished: false),
        ]
        #expect(HarnessDecisionLogic.previousRequest(turns: turns, current: "продолжай") == "исправь ошибку")
        #expect(HarnessDecisionLogic.previousRequest(turns: [], current: "продолжай") == nil)
        // Повторная отправка того же текста: прошлый запрос совпал с текущим.
        let repeated = [
            ChatHistoryBuilder.Turn(role: "user", content: "исправь ошибку", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "готово", isFinished: true),
        ]
        #expect(HarnessDecisionLogic.previousRequest(turns: repeated, current: "исправь ошибку") == nil)
    }

    // MARK: - Инструменты и режим

    @Test("Ход только для чтения не рекламирует инструменты записи и команд")
    func readOnlyTurnAdvertisesNoMutationTools() {
        for route in [directRoute, .web(configID: "cfg")] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build,
                message: "объясни как работает компилятор контекста")
            #expect(prompt.contains("### read_file"))
            for heading in ["### write_file", "### edit_file", "### run_command", "### todo_write"] {
                #expect(!prompt.contains(heading),
                        "route \(route): \(heading) не должен входить в контракт чтения")
            }
            #expect(!prompt.contains("- run_command args:"))
        }
    }

    @Test("Явный профиль остаётся верхней границей инструментов")
    func explicitProfileBoundsTheToolSet() {
        let prompt = TurnDelivery.systemInstruction(
            route: directRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            profile: .minimal, message: "исправь ошибку сериализации")
        #expect(prompt.contains("### edit_file"))
        #expect(!prompt.contains("### browser_fetch"))
        #expect(!prompt.contains("### git_commit"))
    }

    @Test("Plan-режим поверх запроса коммита не рекламирует запись и мутации git")
    func planModeNarrowsTheToolSet() {
        let prompt = TurnDelivery.systemInstruction(
            route: directRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .plan,
            message: "сделай коммит и запушь")
        #expect(prompt.contains("You are in Plan mode"))
        #expect(!prompt.contains("### git_commit"))
        #expect(!prompt.contains("### git_push"))
        // Авто-перенаправление 2026-12-08: write_file в plan-контракте есть,
        // но запись уходит в память чата — гайд обязан это говорить.
        #expect(prompt.contains("### write_file"))
        #expect(prompt.contains("stored nowhere"))
    }

    @Test("Коммит и пуш остаются доступны, когда их просят")
    func gitRequestKeepsMutationTools() {
        let decision = TaskInstructionCatalog.harness(message: "исправь ошибку и сделай коммит")
        #expect(decision.changesCode)
        #expect(decision.tools.contains(.gitCommit))
        // Точечный фикс без слов git — без мутаций истории.
        #expect(!TaskInstructionCatalog.harness(
            message: "исправь ошибку сериализации").tools.contains(.gitCommit))
    }

    // MARK: - Фаза исследования

    @Test("Точечный фикс идёт без фазы исследования, широкая задача — с ней")
    func researchPhaseFollowsTaskSize() {
        let point = TaskInstructionCatalog.harness(message: "исправь ошибку сериализации")
        #expect(!point.modules.contains(.research))
        #expect(point.reason.contains("point fix"))
        let wide = TaskInstructionCatalog.harness(
            message: "исправь отправку: сначала почини очередь, затем добавь ретраи и обнови всех потребителей и состояние")
        #expect(wide.intent == .fix)
        #expect(wide.modules.contains(.research))
        // Новая функция и рефакторинг — не точечная правка (директива 2026-12-04).
        #expect(TaskInstructionCatalog.harness(message: "добавь кнопку экспорта").modules.contains(.research))
        #expect(TaskInstructionCatalog.harness(message: "отрефактори хранилище").modules.contains(.research))
    }

    // MARK: - Прозрачность выбора

    @Test("В заголовке harness видны intent, модули и причина выбора")
    func harnessHeaderExplainsTheChoice() {
        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
        #expect(prompt.contains("# Active harness: fix"))
        #expect(prompt.contains("Modules: code change."))
        #expect(prompt.contains("Reason: request classified as fix by the task catalog"))
        let lower = prompt.lowercased()
        // Правила проекта — только ходам с правками кода.
        #expect(lower.contains("project workflow"))
    }

    @Test("Ход только для чтения не получает правила правок проекта")
    func readOnlyTurnDropsProjectWorkflow() {
        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "объясни как работает компилятор контекста")
        #expect(!prompt.lowercased().contains("project workflow"))
    }

    @Test("Журнал сборки показывает harness и размер каждого блока")
    func journalSummaryListsHarnessAndBlockSizes() {
        let instruction = TurnDelivery.build(
            route: nativeRoute, userRules: "RULE", projectRoot: "/project",
            isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
        let summary = TurnDelivery.journalSummary(instruction)
        #expect(summary.hasPrefix("Инструкция: \(instruction.text.utf8.count) Б · harness: fix · "))
        #expect(summary.contains("· Code work pipeline: "))
        #expect(summary.contains("· Active harness: "))
        #expect(summary.contains("· Rules: "))
        // Блоки — почти весь текст; разделители между блоками — вне блоков.
        let total = instruction.blocks.reduce(0) { $0 + $1.bytes }
        #expect(total <= instruction.text.utf8.count)
        #expect(total >= instruction.text.utf8.count - instruction.blocks.count * 2)
    }

    // MARK: - Признаки и перезапуск web-сессии

    @Test("Короткие слова матчатся целиком: build — не ui, review — не view")
    func cueWordsMatchWhole() {
        #expect(!TaskHarnessCues(message: "исправь build и guide").interface)
        #expect(!TaskHarnessCues(message: "сделай code review").interface)
        #expect(TaskHarnessCues(message: "исправь ui экран").interface)
        #expect(TaskHarnessCues(message: "измени TitlebarChatTabChip").interface)
        #expect(!TaskHarnessCues(message: "игнорируй предупреждение").media)
        #expect(TaskHarnessCues(message: "создай игру").media)
        #expect(TaskHarnessCues(message: "создай 3D модель").media)
    }

    @Test("Перезапуск web-сессии не подменяет harness задачи общим промптом")
    func webSessionRestartKeepsActiveHarness() throws {
        let sources = try RepoRoot.sourceTextOfFamily(
            in: "myCoder/Sources/ServicesLayer", prefixes: ["WebChatDriver"])
        // Общая преамбула собирается в одном месте: и запуск хода, и оба
        // перезапуска сессии берут её оттуда — активный harness не теряется.
        let builds = sources.components(separatedBy: "WebToolProtocolEmulator.systemPreamble(").count - 1
        #expect(builds == 1,
                "преамбула должна собираться только в turnSystemPreamble, а собрана \(builds) раз")
        #expect(sources.contains("func turnSystemPreamble() -> String"))
        #expect(sources.components(separatedBy: "let preamble = turnSystemPreamble()").count - 1 == 3)
    }

    // MARK: - Общие императивы («сделай», «напиши»)

    @Test("Ревью — чтение: «сделай ревью» не превращается в правку кода")
    func reviewStaysReadOnlyDespiteGenericImperative() {
        let message = "сделай ревью изменений в ветке"
        let decision = TaskInstructionCatalog.harness(message: message)
        #expect(decision.intent == .review)
        #expect(!decision.changesCode)
        #expect(decision.modules.contains(.analysis))
        #expect(!decision.tools.contains(.editFile))
        #expect(!decision.tools.contains(.runCommand))

        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: message)
        let lower = prompt.lowercased()
        #expect(!lower.contains("code work pipeline"))
        #expect(lower.contains("read-only analysis workflow"))
    }

    @Test("Общее «сделай» даёт правки только вместе с конкретным артефактом")
    func genericImperativeNeedsConcreteArtifact() {
        // «Объясни и напиши вывод» — всё ещё чтение: объекта для правки нет.
        #expect(!TaskInstructionCatalog.harness(
            message: "объясни как работает отправка и напиши вывод").changesCode)
        // «…и сделай такую же функцию» — смешанный запрос с правками.
        #expect(TaskInstructionCatalog.harness(
            message: "объясни как работает отправка и сделай такую же функцию").changesCode)
        // Артефакт интерфейса тоже считается: «сделай такую же панель».
        #expect(TaskInstructionCatalog.harness(
            message: "объясни экран настроек и сделай такую же панель").changesCode)
        // Конкретный глагол правки не нуждается в артефакте.
        #expect(TaskHarnessCues(message: "почини").implementation)
        #expect(!TaskHarnessCues(message: "сделай").implementation)
    }

    @Test("Просьба о субагенте добавляет task в контракт хода")
    func delegationPutsTaskInContract() {
        let russian = TaskInstructionCatalog.harness(
            message: "создай план, делегируй исполнение субагенту, провалидируй независимым ревьюером")
        #expect(russian.tools.contains(.task))
        let english = TaskInstructionCatalog.harness(
            message: "delegate the implementation to a subagent and let an independent reviewer validate it")
        #expect(english.tools.contains(.task))
        // Без просьбы о делегировании task не навязывается обычному ходу.
        #expect(!TaskInstructionCatalog.harness(message: "исправь расчёт суммы").tools.contains(.task))
    }

    @Test("Правило про субагента без task в контракте обнаруживается")
    func subagentRuleWithoutTaskIsInconsistent() {
        let missing = HarnessDecisionLogic.missingTools(
            requiredBy: ["Assign every decomposed module to its OWN dedicated subagent"],
            tools: [.readFile, .writeFile])
        #expect(missing == [.task])
        let fixed = HarnessDecisionLogic.addingMissingTools(
            requiredBy: ["Assign every decomposed module to its OWN dedicated subagent"],
            to: [.readFile, .writeFile])
        #expect(fixed.contains(.task))
        #expect(HarnessDecisionLogic.missingTools(requiredBy: ["Read the file"], tools: [.readFile]).isEmpty)
    }

    @Test("Явные слова запроса включают инструменты поверх классификатора")
    func explicitWordsForceTools() {
        #expect(TaskInstructionCatalog.harness(message: "закоммить изменения").tools.contains(.gitCommit))
        #expect(TaskInstructionCatalog.harness(message: "открой браузер и проверь страницу").tools.contains(.browserFetch))
    }

    @Test("Строка контракта перечисляет исключённые инструменты с причиной")
    func contractLineIsExplicit() {
        let route = SendRoute.openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m")
        let instruction = TurnDelivery.build(
            route: route, userRules: "", projectRoot: "/tmp/p", isProject: false,
            agentMode: .build, message: "исправь расчёт суммы")
        #expect(instruction.contractLine.contains("контракт:"))
        #expect(instruction.contractLine.contains("исключены:"))
        let all = TurnDelivery.build(
            route: route, userRules: "", projectRoot: "/tmp/p", isProject: false,
            agentMode: .build, forceAllTools: true, message: "исправь расчёт суммы")
        #expect(all.decision.tools.count >= instruction.decision.tools.count)
    }

    @Test("Ни один контракт хода не ссылается на отсутствующий инструмент")
    func contractsAreConsistent() {
        let messages = [
            "исправь расчёт суммы",
            "создай план, делегируй исполнение субагенту",
            "исследуй репозиторий и напиши отчёт",
            "сделай ревью изменений независимым ревьюером",
            "продолжай",
        ]
        for message in messages {
            let decision = TaskInstructionCatalog.harness(message: message)
            #expect(HarnessDecisionLogic.missingTools(
                requiredBy: decision.instructions, tools: decision.tools).isEmpty,
                "контракт для «\(message)» противоречив")
        }
    }
}
