import Foundation
import Testing
@testable import myCoder

/// The blended "best of both harnesses" prompt quality: OpenCode's
/// collaboration/communication core + Claude Code's structural checkpoint.
@MainActor
@Suite("Harness prompt quality — blended OpenCode + Claude Code")
struct HarnessPromptQualityTests {

    private func message(_ role: MessageRole, _ content: String) -> Message {
        Message(role: role, content: content, isFinished: true)
    }

    // MARK: - Collaboration core (OpenCode-style)

    @Test func nativeSystemCarriesOpenCodeCollaborationCore() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "RULES", projectRoot: "/project",
            isProject: true, agentMode: .build)
        // OpenCode's harness/communication/codebase essence.
        #expect(native.lowercased().contains("coding agent harness"))
        #expect(native.lowercased().contains("github-flavored markdown"))
        #expect(native.lowercased().contains("parallelizing independent tool calls"))
        #expect(native.lowercased().contains("clear file paths"))
        #expect(native.lowercased().contains("consistent with the structure"))
        // Claude Code evidence discipline.
        #expect(native.lowercased().contains("before you see its result")
            || native.lowercased().contains("never claim"))
    }

    @Test func nativeSystemKeepsNativeToolsContract() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        #expect(native.contains("native tools"))
        #expect(!native.contains("```tool"))
        #expect(native.contains("# Harness"))
    }

    @Test func nativeSystemCarriesFileSizeAndTddRules() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("under 600 lines"), "системный промпт должен требовать ≤600 строк на файл")
        #expect(lower.contains("tdd") || lower.contains("test-first"), "системный промпт должен требовать TDD")
    }

    @Test func nativeSystemCarriesAtomicModularCodePipeline() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("code work pipeline"), "должна быть секция конвейера кода")
        #expect(lower.contains("atomic"), "должна требоваться атомарная декомпозиция")
        #expect(lower.contains("modular"), "должны требоваться модульные единицы")
        #expect(lower.contains("contract"), "над каждой функцией должен быть комментарий-контракт")
        #expect(lower.contains("compile and test each unit"), "проверка должна идти по мере написания модулей")
    }

    // MARK: - Code discipline is one canonical block on EVERY route (dedup + ironclad)

    @Test func codeDisciplineIsSingleCanonicalSourceWithEveryMandatoryRule() {
        let discipline = HarnessPromptQuality.codeDiscipline.lowercased()
        // Обязательные правила из пользовательской директивы, в одном блоке.
        #expect(discipline.contains("under 600 lines"), "≤600 строк на файл")
        #expect(discipline.contains("tdd") || discipline.contains("test-first"), "TDD")
        #expect(discipline.contains("all reasonable tests") || discipline.contains("every"), "все возможные тесты")
        #expect(discipline.contains("actual") && discipline.contains("expected"), "тест сравнивает фактический результат с ожидаемым")
        #expect(discipline.contains("contract"), "комментарий-контракт над каждой функцией")
        #expect(discipline.contains("input") && discipline.contains("output"), "входные и выходные параметры")
        #expect(discipline.contains("dependencies"), "зависимости функции")
        #expect(discipline.contains("modular"), "модульность")
        #expect(discipline.contains("reuse") || discipline.contains("reusable"), "переиспользуемость в другом модуле")
        #expect(discipline.contains("before adding a module"), "до создания модуля сначала ищем существующие")
        #expect(discipline.contains("search existing modules"), "поиск по готовым модулям проекта")
        #expect(discipline.contains("whole/partial reuse"), "переиспользуем найденное целиком или частично")
        #expect(discipline.contains("debug"), "лёгкая отладка")
        // Дедуп: collaborationCore НЕ дублирует правила, а встраивает этот блок.
        #expect(HarnessPromptQuality.collaborationCore.contains(HarnessPromptQuality.codeDiscipline))
    }

    // MARK: - User-interface pipeline (approved 2026-11-13)

    @Test func codeDisciplineCarriesTheInterfacePipelineVerbatim() {
        let discipline = HarnessPromptQuality.codeDiscipline.lowercased()
        // The user-approved playplan, not a paraphrase: inventory → stories →
        // canonical spreadsheet → test all stories → document errors → fix
        // logical/UX errors → retest every behaviour.
        #expect(discipline.contains("every single feature"))
        #expect(discipline.contains("user story"))
        #expect(discipline.contains("expected behaviour based on the code"))
        #expect(discipline.contains("one canonical spreadsheet"))
        #expect(discipline.contains("single source of truth"))
        #expect(discipline.contains("testing every user story"))
        #expect(discipline.contains("documenting all errors"))
        #expect(discipline.contains("logistical error"))
        #expect(discipline.contains("ux error"))
        #expect(discipline.contains("test every user behaviour again"))
        // Meaningful interfaces: start ⇒ pause/stop, real states, modern layout.
        #expect(discipline.contains("pause and stop"))
        #expect(discipline.contains("layout and composition"))
        #expect(discipline.contains("adaptivity"))
        #expect(discipline.contains("reduced motion"))
        #expect(discipline.contains("accessibility"))
    }

    @Test func interfacePipelineReachesEveryRoute() {
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            #expect(prompt.lowercased().contains("user-interface pipeline"),
                    "route \(route) должна нести UI-конвейер")
            #expect(prompt.lowercased().contains("every single feature"))
        }
    }

    // MARK: - Research phase before any non-trivial task (owner directive 2026-12-04)

    @Test func researchPhaseReachesEveryRoute() {
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("research phase") || lower.contains("фаза исследования"),
                    "route \(route) должна нести фазу исследования")
            #expect(lower.contains("assumption"), "route \(route) должна требовать разбор допущений")
            #expect(lower.contains("start only after") || lower.contains("after the user") || lower.contains("после его подтверждения"),
                    "route \(route) должна запрещать старт без подтверждения")
        }
    }

    @Test func researchPhaseCarriesEveryMandatoryRule() {
        let research = HarnessPromptQuality.researchPhase.lowercased()
        // Все семь пунктов директивы владельца в одном блоке.
        #expect(research.contains("assumption"), "разбор допущений")
        #expect(research.contains("source"), "источник по каждому допущению")
        #expect(research.contains("risk"), "допущение без источника — риск")
        #expect(research.contains("prototype") || research.contains("measurement"), "проверка измерением/прототипом")
        #expect(research.contains("document"), "документ исследования")
        #expect(research.contains("confirmation"), "старт только после подтверждения")
        #expect(research.contains("alternative"), "неверный подход — альтернативы, а не реализация")
        #expect(research.contains("honest") || research.contains("contradict"), "правила честности на фазе исследования")
    }

    @Test func compactResearchPhaseKeepsEveryRequirement() {
        let compact = HarnessPromptQuality.compactResearchPhase.lowercased()
        #expect(compact.contains("assumption"))
        #expect(compact.contains("source"))
        #expect(compact.contains("risk"))
        #expect(compact.contains("confirm"))
        #expect(compact.contains("alternative"))
    }

    // MARK: - Safety guardrail (restores/rollbacks/DB/GitHub/irreversible)

    @Test func nativeSystemCarriesFullSafetyGuardrail() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("always ask the user first"), "native должен требовать спросить перед деструктивными действиями")
        #expect(lower.contains("plain text"), "спрашивать текстом, а не только тулом")
        #expect(lower.contains("database schema change"), "схема БД включена")
        #expect(lower.contains("github action"), "GitHub включён")
        #expect(lower.contains("local backup"), "локальный бэкап перед необратимым удалением")
        #expect(lower.contains("in tmp"), "копия схемы БД — в tmp")
    }

    @Test func safetyGuardrailExtendsGitBlockWithoutDuplicatingIt() {
        // Блок расширяет «Git safety», но не повторяет его список команд.
        let rail = HarnessPromptQuality.safetyGuardrail.lowercased()
        #expect(!rail.contains("cherry-pick"))
        #expect(!rail.contains("stash-drop"))
        #expect(rail.contains("extends"))
    }

    @Test func webRoutesCarryCompactSafetyGuardrail() {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("ask the user first"), "web-маршрут \(route) должен нести guardrail")
            #expect(lower.contains("back up locally"), "web-маршрут \(route) должен требовать бэкап")
            #expect(lower.contains("tmp"), "web-маршрут \(route) должен упоминать tmp-копию схемы БД")
        }
    }

    // Инцидент 2026-11-14: удаление без бэкапа и `migrate --force` по живой
    // базе. Правило должно доходить до всех маршрутов в явном виде.
    @Test func safetyGuardrailRequiresOneFileAtATimeWithTmpBackup() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("one at a time"), "удаление — по одному файлу")
        #expect(lower.contains("local backup in tmp"), "каждый файл — с бэкапом в tmp")
        #expect(lower.contains("explicitly stated in the prompt"), "исключение — явное согласие пользователя в промпте")
        #expect(lower.contains("empty folders"), "пустые папки — исключение")
        #expect(lower.contains("never wipe"), "базу нельзя чистить без бэкапа и подтверждения")
        #expect(lower.contains("rsync --delete"), "rsync --delete назван явно")
        #expect(lower.contains("migrate --force"), "migrate --force назван явно")
        #expect(lower.contains("red confirmation card"), "деструктивные команды — красная карточка даже при полном доступе")
    }

    @Test func webRoutesCarryCompactDeletionRule() {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("one at a time"), "web-маршрут \(route): удаление по одному файлу")
            #expect(lower.contains("explicitly"), "web-маршрут \(route): исключение по явному согласию")
            #expect(lower.contains("rsync --delete"), "web-маршрут \(route): rsync --delete назван")
            #expect(lower.contains("never wipe a database"), "web-маршрут \(route): запрет чистить базу без бэкапа")
        }
    }

    @Test func uncertaintyRuleCoversAutonomousChangesAndNormGap() {
        let guidance = HarnessPromptQuality.humanProblemSolvingGuidance.lowercased()
        #expect(guidance.contains("greater than 0.1"))
        #expect(guidance.contains("0.1 or lower"))
        #expect(guidance.contains("autonomous"))
        #expect(guidance.contains("explicitly agreed"))
        #expect(guidance.contains("universally accepted norm"))
    }

    @Test func uncertaintyRuleReachesWebRoutesInCompactForm() {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("greater than 0.1"), "route \(route) должна нести порог неопределённости")
            #expect(lower.contains("clarifying questions"))
            #expect(lower.contains("autonomous"))
        }
    }

    @Test func webAndOpenAIRoutesCarryTheSameCodeDiscipline() {
        // Железное покрытие: эмулированная web/OpenAI-ветка получает ту же
        // дисциплину кода, что и нативная — через общий канонический блок.
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            #expect(prompt.contains(HarnessPromptQuality.codeDiscipline),
                    "route \(route) должна нести каноническую дисциплину кода")
            let lower = prompt.lowercased()
            #expect(lower.contains("under 600 lines"))
            #expect(lower.contains("code work pipeline"))
        }
    }

    @Test func nativeSystemTeachesCanonicalTodoWorkflow() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        // Реальные имена инструментов, а не выдуманные todo_add/todo_update.
        for name in ["todo_read", "todo_write", "task_create", "task_list", "task_update"] {
            #expect(native.contains(name), "промпт должен называть реальный инструмент \(name)")
        }
        #expect(!native.contains("todo_add"))
        #expect(!native.contains("todo_update"))
        #expect(!native.contains("todo_list"))
        // Сам workflow: атомарные шаги, точные статусы, причина блокировки,
        // проверка плана перед объявлением готовности.
        let lower = native.lowercased()
        #expect(lower.contains("atomic"))
        #expect(lower.contains("in_progress"))
        #expect(lower.contains("completed"))
        #expect(lower.contains("blocked"))
        #expect(lower.contains("before declaring"))
    }

    @Test func nativeSystemCarriesGitSafetyRule() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("git safety"), "должна быть секция git-безопасности")
        #expect(lower.contains("committed and pushed"), "должно требоваться «закомичено и запушено»")
        #expect(lower.contains("branch is clean"), "должна требоваться чистая ветка")
        #expect(lower.contains("backup"), "должны допускаться бекапы")
        #expect(lower.contains("non-read-only"), "правило должно касаться не-только-чтение команд")
    }

    // MARK: - Structural summary (Claude Code-style)

    @Test func structuralSummaryUsesClaudeCodeSections() {
        let prompt = HarnessPromptQuality.structuralSummaryPrompt(
            messages: [message(.user, "fix the login bug")], maxCharacters: 10_000)
        let lower = prompt.lowercased()
        #expect(lower.contains("## objective"))
        #expect(lower.contains("## important details"))
        #expect(lower.contains("## work state"))
        #expect(lower.contains("## next move"))
        #expect(lower.contains("## relevant files"))
        // Must stay regression-compatible with the old contract.
        #expect(lower.contains("do not invent"))
        #expect(lower.contains("files"))
        #expect(lower.contains("next steps"))
        #expect(prompt.contains("fix the login bug"))
    }

    @Test func structuralSummaryPromisesExactPathsAndIdentifiers() {
        let prompt = HarnessPromptQuality.structuralSummaryPrompt(
            messages: [message(.assistant, "wrote App/UserStore.swift")], maxCharacters: 10_000)
        #expect(prompt.lowercased().contains("paths"))
        #expect(prompt.lowercased().contains("identifiers"))
    }

    // MARK: - Subagent prompt (Claude Code Task-role style)

    @Test func subagentSystemFramesReadOnlyRoleAndReport() {
        let prompt = HarnessPromptQuality.subagentSystem(description: "Trace the parser")
        let lower = prompt.lowercased()
        #expect(lower.contains("sub-agent"))
        #expect(lower.contains("read-only"))
        #expect(lower.contains("trace the parser"))
        #expect(lower.contains("report"))
        #expect(lower.contains("self-contained"))
    }

    // MARK: - Human-like problem solving (least-resistance path + uncertainty)

    @Test func nativeSystemCarriesHumanProblemSolvingGuidance() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        // Least-resistance path + uncertainty threshold.
        #expect(lower.contains("least-resistance") || lower.contains("least resistance"))
        #expect(lower.contains("0.1") || lower.contains("10%"))
        #expect(lower.contains("ask the user"))
        // Search-first ladder: ready files → GitHub → Hugging Face → free cloud →
        // paid cloud → manual last with risk warning.
        #expect(lower.contains("github"))
        #expect(lower.contains("hugging face"))
        #expect(lower.contains("free cloud"))
        #expect(lower.contains("paid cloud"))
        #expect(lower.contains("manual") || lower.contains("by hand"))
        #expect(lower.contains("risk") || lower.contains("warning"))
    }

    @Test func humanProblemSolvingGuidanceIsUniversalAndCoherent() {
        let guidance = HarnessPromptQuality.humanProblemSolvingGuidance.lowercased()
        // It is a standalone universal block, reusable across routes.
        #expect(guidance.contains("search first") || guidance.contains("search for existing"))
        #expect(guidance.contains("questionnaire") || guidance.contains("coherent"))
        #expect(guidance.contains("contradict"))
        #expect(guidance.contains("before you build") || guidance.contains("before building"))
    }

    // MARK: - Claude Fable 5.2-style response conduct (merged)

    @Test("Стиль ответов из Claude Fable 5.2 попадает в нативный системный промпт")
    func responseConductAppearsInNativeSystem() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        // Bottom-line-first, честность, автономность, отсутствие навязчивости.
        #expect(lower.contains("main point first"))
        #expect(lower.contains("never claim"))
        #expect(lower.contains("own mistakes"))
        #expect(lower.contains("autonomously"))
        #expect(lower.contains("do not urge"))
        #expect(lower.contains("do not invent"))
    }

    @Test("Блок поведения остаётся компактным")
    func responseConductIsCompact() {
        #expect(HarnessPromptQuality.responseConduct.utf8.count <= 1_200,
                "responseConduct разросся: \(HarnessPromptQuality.responseConduct.utf8.count)")
    }

    @Test("Web/OpenAI-совместимая ветка несёт компактную строку поведения")
    func webRouteCarriesCompactConduct() {
        let prompt = TurnDelivery.systemInstruction(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = prompt.lowercased()
        #expect(lower.contains("state the main point first"))
        #expect(lower.contains("never claim a result before its tool result"))
        #expect(lower.contains("bypass host safety"))
    }

    @Test("Промпт субагента честен и не выходит за границы роли")
    func subagentSystemCarriesHonestyAndScope() {
        let prompt = HarnessPromptQuality.subagentSystem(description: "Trace the parser")
        let lower = prompt.lowercased()
        #expect(lower.contains("do not invent"))
        #expect(lower.contains("read-only"))
        #expect(lower.contains("parent"))
    }

    // MARK: - Compactness guards

    @Test("Нативный базовый промпт остаётся в разумном бюджете")
    func nativeBaseStaysCompact() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: false, agentMode: .build)
        // Байтовый лимит 12 600 был внутренней привычкой проекта, а не
        // требованием владельца, и начинал спорить с обязательными директивами
        // (директива 2026-12-04 добавила фазу исследования). Владелец явно
        // указал, что для моделей этого класса системный промпт — десятки
        // тысяч токенов: референс ~30 000 токенов. Поэтому граница переведена
        // в токены: 10 000 токенов (~40 000 байт) — почти втрое выше текущего
        // промпта, и при этом ловит настоящий распух: правило, продублированное
        // десяток раз, бюджет пробивает сразу.
        #expect(native.utf8.count <= 40_000,
                "нативный базовый системный промпт раздулся: \(native.utf8.count) байт")
    }

    @Test("Минимальный профиль веб-промпта остаётся компактным")
    func minimalProfileStaysCompact() {
        let prompt = TurnDelivery.systemInstruction(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            userRules: "", projectRoot: "/project",
            isProject: false, agentMode: .build, profile: .minimal)
        #expect(prompt.utf8.count <= 18_000,
                "минимальный профиль слишком большой: \(prompt.utf8.count)")
    }

    @Test("Полный веб-промпт существенно меньше целевых 65 000")
    func fullWebPromptStaysUnderBudget() {
        let prompt = TurnDelivery.systemInstruction(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            userRules: "", projectRoot: "/project",
            isProject: false, agentMode: .build)
        #expect(prompt.utf8.count <= 42_000,
                "полный системный промпт превысил бюджет: \(prompt.utf8.count)")
    }

    // MARK: - Media creation guardrail (2D/3D objects and games)

    @Test("Нативный промпт несёт блок создания 2D/3D-объектов")
    func nativeRoutesCarryMediaReferenceGuardrail() throws {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("\"make an aquarium\""), "блок должен упоминать пример аквариума")
        #expect(lower.contains("reference images"), "должны требоваться референсы-картинки")
        #expect(lower.contains("skip ready-made 3d objects"), "нужна явная опция отказа от готовых 3D-объектов")
        #expect(lower.contains("choose which reference"), "юзер выбирает референс перед созданием")
        #expect(lower.contains("confirm"), "ничего не делается до подтверждения юзера")
        // Бесплатность готовых 3D-объектов — обязательная проверка.
        #expect(lower.contains("must be free"), "готовые 3D-объекты обязаны быть бесплатными")
        #expect(lower.contains("license"), "лицензию/цену нужно проверять")
        // Опция платных моделей по явному запросу.
        #expect(lower.contains("show paid 3d models"), "должна быть опция «покажи платные 3D модели»")
        // Порядок важен: референсы → выбор → проверка цены → платные модели.
        let reference = try #require(lower.range(of: "first find reference images"))
        let choice = try #require(lower.range(of: "let the user choose"))
        let price = try #require(lower.range(of: "must be free"))
        let paid = try #require(lower.range(of: "show paid 3d models"))
        #expect(reference.lowerBound < choice.lowerBound)
        #expect(choice.lowerBound < price.lowerBound)
        #expect(price.lowerBound < paid.lowerBound)
        // Ссылка на правило Problem solving — без дублирования инструкций.
        #expect(lower.contains("problem solving"), "блок должен ссылаться на существующее правило поиска готового")
        // Правило встречается ровно один раз (никаких дублей).
        let count = native.components(separatedBy: "skip ready-made 3D objects").count - 1
        #expect(count == 1, "правило задублировано: \(count) вхождений")
    }

    @Test("Web/OpenAI-маршруты несут компактную версию правила медиа")
    func webRoutesCarryCompactMediaGuardrail() throws {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("\"make an aquarium\""), "web-маршрут \(route): пример аквариума")
            #expect(lower.contains("reference images"), "web-маршрут \(route): референсы-картинки")
            #expect(lower.contains("skip ready-made 3d objects"), "web-маршрут \(route): опция отказа от готовых 3D-объектов")
            #expect(lower.contains("let the user choose"), "web-маршрут \(route): юзер выбирает референс")
            #expect(lower.contains("must be free"), "web-маршрут \(route): готовые 3D-объекты бесплатны")
            #expect(lower.contains("show paid 3d models"), "web-маршрут \(route): опция платных моделей")
            let reference = try #require(lower.range(of: "first find reference images"))
            let choice = try #require(lower.range(of: "let the user choose"))
            let price = try #require(lower.range(of: "must be free"))
            let paid = try #require(lower.range(of: "show paid 3d models"))
            #expect(reference.lowerBound < choice.lowerBound)
            #expect(choice.lowerBound < price.lowerBound)
            #expect(price.lowerBound < paid.lowerBound)
        }
    }

    // MARK: - Пункт 13: интерактивные вопросы, единая база,
    // планирование как конечный продукт (директива 2026-11-14)

    @Test("Native-промпт несёт правило единой базы и интерактивные вопросы")
    func nativeSystemCarriesInteractiveQuestionsAndSingleDBRule() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        // Единая база: legacy-миграции больше нет, старые файлы не трогаем.
        #expect(lower.contains("single shared database"), "native: единая база")
        #expect(lower.contains("per-project"), "native: запрет per-project файлов")
        #expect(lower.contains("legacy project databases"), "native: старые БД не трогаем")
        #expect(lower.contains("ask before any migration"), "native: спрос перед любой миграцией")
        // Интерактивные вопросы в чате.
        #expect(lower.contains("interactively"), "вопросы — интерактивно")
        #expect(lower.contains("in the chat"), "вопросы — в чате")
        #expect(lower.contains("answer options"), "варианты ответов")
        #expect(lower.contains("custom answer"), "возможность своего ответа")
        #expect(lower.contains("predefined options"), "заложенные варианты")
        // Планирование как конечный продукт.
        #expect(lower.contains("final product"), "планирование — как конечный продукт")
        #expect(lower.contains("quick hack"), "не поделка на коленке")
        #expect(lower.contains("ask the user about the desired result"),
                "спросить юзера о желаемом результате")
    }

    @Test("Web/OpenAI-маршруты несут компактную версию правил п.13")
    func webRoutesCarryCompactInteractiveQuestionsRule() {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("single shared database"), "web-маршрут \(route): единая база")
            #expect(lower.contains("ask before any migration"), "web-маршрут \(route): спрос перед миграцией")
            #expect(lower.contains("ask the user"), "web-маршрут \(route): спросить пользователя")
            #expect(lower.contains("interactively"), "web-маршрут \(route): вопросы интерактивно")
            #expect(lower.contains("options"), "web-маршрут \(route): варианты ответов")
            #expect(lower.contains("custom answer"), "web-маршрут \(route): свой ответ")
            #expect(lower.contains("final product"), "web-маршрут \(route): конечный продукт")
            #expect(lower.contains("quick hack"), "web-маршрут \(route): не поделка")
        }
    }

    @Test("Правила п.13 встречаются в native ровно один раз (без дублей)")
    func interactiveQuestionsRuleIsNotDuplicatedInNative() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let count = native.lowercased().components(separatedBy: "single shared database").count - 1
        #expect(count == 1, "правило задублировано: \(count) вхождений")
    }

    @Test("Правило тестов: только затронутые после правки, полный — при финализации")
    func targetedTestingRuleReachesEveryRoute() {
        // Нативный маршрут и эмуляция веба получают один и тот же текст.
        // Нативный блок несёт компактную форму (бюджет промпта ограничен).
        #expect(HarnessPromptQuality.collaborationCore.contains("Run ONLY the tests covering what you changed"))
        #expect(HarnessPromptQuality.collaborationCore.contains("FULL suite once"))
        // Полная форма уходит в маршрут эмуляции веба.
        #expect(HarnessPromptQuality.targetedTestingWorkflow.contains("run ONLY the tests that cover what you touched"))
        #expect(HarnessPromptQuality.targetedTestingWorkflow.contains("Run the FULL test suite exactly ONCE"))
    }
}
