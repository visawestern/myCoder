import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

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
        // Дедуп: стабильное ядро не таскает правила кода. Блок приходит ровно
        // один раз модулем хода с правками и отсутствует в ходе только для
        // чтения (owner design 2026-12-04: harness под задачу).
        #expect(!HarnessPromptQuality.collaborationCore.contains(HarnessPromptQuality.codeDiscipline))
        let fix = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
        #expect(fix.components(separatedBy: HarnessPromptQuality.codeDiscipline).count == 2,
                "канонический блок должен входить в промпт правки ровно один раз")
        let explain = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: "объясни как работает отправка")
        #expect(!explain.contains(HarnessPromptQuality.codeDiscipline),
                "ход только для чтения не получает конвейер правок кода")
    }

    // MARK: - Linter and enforced coding standards (owner directive 2026-12-05)

    @Test func codeDisciplineRequiresLinterAndEnforcedConventions() {
        let discipline = HarnessPromptQuality.codeDiscipline.lowercased()
        // Линтер обязателен для каждого проекта, а не только для новых.
        #expect(discipline.contains("every project"), "правило про каждый проект")
        #expect(discipline.contains("code-quality linter"), "линтер контроля качества обязателен")
        #expect(discipline.contains("swiftlint") && discipline.contains("eslint")
                && discipline.contains("ruff") && discipline.contains("golangci-lint")
                && discipline.contains("clippy"),
                "стековые линтеры названы для всех типов проектов")
        #expect(discipline.contains("check/build/ci"), "линтер подключён к проверке/сборке/CI")
        // Стандарты не только описаны, но и принудительно проверяются.
        #expect(discipline.contains("enforce coding standards"), "стандарты принудительно проверяются")
        #expect(discipline.contains("machine-checkable"), "правила живут в проверяемом конфиге")
        #expect(discipline.contains("architecture") && discipline.contains("documentation"),
                "архитектурные и документальные стандарты")
        #expect(discipline.contains("never replace or weaken it silently"),
                "существующий линтер не ослабляется молча")
        #expect(discipline.contains("every project type"), "правило для всех типов проектов")
        #expect(discipline.contains("markdownlint"), "docs-only проект тоже получает проверку")
    }

    @Test func linterAndConventionRulesReachEveryRoute() {
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
            let lower = prompt.lowercased()
            #expect(lower.contains("code-quality linter"), "route \(route): линтер")
            #expect(lower.contains("enforce coding standards"), "route \(route): стандарты")
            #expect(lower.contains("architecture") && lower.contains("documentation"),
                    "route \(route): архитектура и документация")
            #expect(lower.components(separatedBy: "code-quality linter").count == 2,
                    "route \(route): правило линтера не задублировано")
        }
    }

    // MARK: - Engineering delivery gate (owner directive 2026-12-07)

    @Test func deliveryGateRequiresEvidenceRubricAndFinalReport() {
        let gate = HarnessPromptQuality.deliveryGate.lowercased()
        #expect(gate.contains("evidence"), "готовность доказывается проверками")
        #expect(gate.contains("compilation is not proof"), "компиляция не доказательство")
        #expect(gate.contains("95"), "порог 95% на каждый пункт и общий")
        #expect(gate.contains("weighted"), "взвешенная рубрика оценки")
        #expect(gate.contains("critical"), "критические требования обязательны")
        #expect(gate.contains("three"), "правило трёх неудачных попыток")
        #expect(gate.contains("independent"), "независимая проверка результата")
        #expect(gate.contains("real product") || gate.contains("launch the app") || gate.contains("run the app"),
                "реальный запуск приложения, а не только тесты")
        #expect(gate.contains("final report"), "финальный отчёт с доказательствами")
        #expect(gate.contains("blocked") && gate.contains("partial") && gate.contains("failed"),
                "честные статусы кроме DONE")
        #expect(gate.contains("never manufacture a pass") || gate.contains("do not disable"),
                "запрет формального прохождения проверок")
    }

    @Test func deliveryGateReachesEveryCodeRouteOnceAndNotReadOnly() {
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
            #expect(prompt.contains(HarnessPromptQuality.deliveryGate),
                    "route \(route): gate готовности")
            #expect(prompt.components(separatedBy: HarnessPromptQuality.deliveryGate).count == 2,
                    "route \(route): gate не задублирован")
        }
        let explain = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, message: "объясни как работает отправка")
        #expect(!explain.contains(HarnessPromptQuality.deliveryGate),
                "ход только для чтения не получает gate правок")
    }

    // MARK: - Atomic modules isolated in separate subagent chats (owner directive 2026-12-05)

    @Test func atomicModulesUseDedicatedSubagentsAndHostileValidation() {
        let decomposition = HarnessPromptQuality.atomicTaskDecomposition.lowercased()
        #expect(decomposition.contains("own dedicated subagent"), "каждый атом — отдельный субагент")
        #expect(decomposition.contains("separate chat/session"), "отдельный чат/сессия на модуль")
        #expect(decomposition.contains("only its assigned module"), "работа только над своим модулем")
        #expect(decomposition.contains("must not edit neighbouring modules"), "чужие модули не трогаем")
        #expect(decomposition.contains("must not depend on their internal implementation"),
                "без привязки к внутренностям соседних модулей")
        #expect(decomposition.contains("only through the declared interface"),
                "интеграция только через объявленный интерфейс")
        #expect(decomposition.contains("letters in a phone-number field"),
                "защита от дурака: текст в поле телефона")
        #expect(decomposition.contains("wrongly typed input"), "ошибочные типы входа")
        #expect(decomposition.contains("rejected or safely normalized"), "невалидный вход отклоняется безопасно")
        #expect(decomposition.contains("never silently coerced"), "без молчаливого приведения типов")
    }

    @Test func atomicIsolationRulesReachEveryCodeRouteOnce() {
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
            let lower = prompt.lowercased()
            #expect(lower.contains("own dedicated subagent"), "route \(route): отдельный субагент")
            #expect(lower.contains("separate chat/session"), "route \(route): отдельный чат")
            #expect(lower.contains("letters in a phone-number field"), "route \(route): hostile validation")
            #expect(lower.components(separatedBy: "own dedicated subagent").count == 2,
                    "route \(route): правило изоляции не задублировано")
        }
    }

    // MARK: - User-interface pipeline (approved 2026-11-13)

    @Test func codeDisciplineCarriesTheInterfacePipelineVerbatim() {
        // UI-конвейер — отдельный модуль: текст тот же, подключается только
        // задачам, которые меняют интерфейс.
        let discipline = HarnessPromptQuality.interfaceDiscipline.lowercased()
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
        // Директива владельца (2026-12-12): глубина глубокого исследования.
        #expect(research.contains("50 sources"), "не менее 50 источников")
        #expect(research.contains("5 links"), "глубина до 5 ссылок")
        #expect(research.contains("10 sources at each level"), "по 10 на каждом уровне")
    }

    @Test func compactResearchPhaseKeepsEveryRequirement() {
        let compact = HarnessPromptQuality.compactResearchPhase.lowercased()
        #expect(compact.contains("assumption"))
        #expect(compact.contains("source"))
        #expect(compact.contains("risk"))
        #expect(compact.contains("confirm"))
        #expect(compact.contains("alternative"))
        #expect(compact.contains("50 sources"), "compact: не менее 50 источников")
        #expect(compact.contains("10 sources at each level"), "compact: по 10 на каждом уровне")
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
        #expect(lower.contains("direct permission"), "опасный git требует прямого разрешения")
        #expect(lower.contains("git_checkout"), "checkout назван явно")
        #expect(lower.contains("run_command"), "git из shell запрещён")
        #expect(lower.contains("one file at a time"), "файлы чинятся вручную по одному")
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
        let autonomous = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, interactionMode: .autonomous)
        let lower = autonomous.lowercased()
        // Bottom-line-first, честность, автономность, отсутствие навязчивости.
        #expect(lower.contains("main point first"))
        #expect(lower.contains("never claim"))
        #expect(lower.contains("own mistakes"))
        #expect(lower.contains("autonomously"))
        #expect(lower.contains("do not urge"))
        #expect(lower.contains("do not invent"))
        // По умолчанию режим «спросить»: автономность не отправляется.
        let asking = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build).lowercased()
        #expect(!asking.contains("work autonomously"))
        #expect(asking.contains("ask the user"))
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

    // MARK: - Size diagnostics (owner directive 2026-12-05: no byte budgets)

    /// Статический базовый промпт (без диалога, файлов проекта и прочего
    /// динамического контекста) измеряется, а не урезается. Владелец прямо
    /// запретил байтовые бюджеты harness: «пусть делает такой, который надо».
    /// Единственный стоп — немыслимый предел 64 000 ТОКЕНОВ статической базы:
    /// при его превышении нужна аргументированная ошибка и решение владельца,
    /// а не молчаливая обрезка правил. Современные модели держат 200 000+,
    /// поэтому до потолка здесь больше чем десятикратный запас.
    @Test("Статическая база промпта измерена и далека от предела 64 000 токенов")
    func staticBaseIsMeasuredAndFarBelowHardCeiling() {
        let profiles: [(String, String)] = [
            ("native-base", TurnDelivery.systemInstruction(
                route: .mimoServe, userRules: "", projectRoot: "/project",
                isProject: false, agentMode: .build)),
            ("native-project", TurnDelivery.systemInstruction(
                route: .mimoServe, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)),
            ("web-minimal", TurnDelivery.systemInstruction(
                route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
                userRules: "", projectRoot: "/project",
                isProject: false, agentMode: .build, profile: .minimal)),
            ("web-full", TurnDelivery.systemInstruction(
                route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
                userRules: "", projectRoot: "/project",
                isProject: false, agentMode: .build))
        ]
        for (name, prompt) in profiles {
            let tokens = ContextUsageLogic.estimateTokens(prompt)
            #expect(tokens < 64_000,
                    "\(name): статическая база \(tokens) токенов — предел 64 000")
        }
    }

    // MARK: - Kickoff выбора стека и дизайна (owner directive 2026-12-06)

    @Test func projectKickoffChoicesCarriesEveryMandatoryRule() {
        let block = HarnessPromptQuality.projectKickoffChoices.lowercased()
        #expect(block.contains("before writing code") || block.contains("before programming"),
                "выбор — до программирования")
        #expect(block.contains("stack") && block.contains("engine"),
                "варианты стека/движка")
        #expect(block.contains("design"), "варианты дизайна")
        #expect(block.contains("reference"), "референсы показаны пользователю")
        #expect(block.contains("advantage") && block.contains("disadvantage"),
                "плюсы и минусы каждого варианта")
        #expect(block.contains("free") && block.contains("license"),
                "готовые бесплатные паки/шаблоны проверяются по лицензии")
        #expect(block.contains("template"), "шаблоны как готовые полноценные варианты")
        #expect(block.contains("motion"), "домен motion со своими стандартами")
        #expect(block.contains("3d") && block.contains("game engine") && block.contains("gui"),
                "домен 3D/игр: дизайн = GUI в игровом движке")
        #expect(block.contains("world-class") || block.contains("best"),
                "качество по лучшим мировым стандартам своей области")
        #expect(block.contains("choose") || block.contains("choice"),
                "выбор отдаётся пользователю")
    }

    @Test func compactProjectKickoffChoicesKeepsEveryRequirement() {
        let compact = HarnessPromptQuality.compactProjectKickoffChoices.lowercased()
        #expect(compact.contains("stack") || compact.contains("engine"))
        #expect(compact.contains("design"))
        #expect(compact.contains("reference"))
        #expect(compact.contains("advantage") && compact.contains("disadvantage"))
        #expect(compact.contains("free") && compact.contains("license"))
        #expect(compact.contains("before"))
    }

    @Test func kickoffChoicesAttachWithResearchModuleOnBothRoutes() {
        let researchDecision = HarnessDecision(
            intent: .add, profile: .standard,
            modules: [.research, .codeChange],
            instructions: [], usesPlannerInstructions: false,
            source: .catalog, reason: "test", isGeneral: false, tools: []
        )
        let native = HarnessPromptQuality.nativeBlocks(for: researchDecision, agentMode: .build)
        #expect(native.contains { $0.title == "Project kickoff choices" && $0.text == HarnessPromptQuality.projectKickoffChoices },
                "native research-ход несёт полный блок выбора")

        let web = HarnessPromptQuality.webBlocks(for: researchDecision)
        #expect(web.contains { $0.title == "Project kickoff choices" && $0.text == HarnessPromptQuality.compactProjectKickoffChoices },
                "web research-ход несёт компактный блок выбора")

        let plainDecision = HarnessDecision(
            intent: .fix, profile: .standard,
            modules: [.codeChange],
            instructions: [], usesPlannerInstructions: false,
            source: .catalog, reason: "test", isGeneral: false, tools: []
        )
        #expect(!HarnessPromptQuality.nativeBlocks(for: plainDecision, agentMode: .build)
            .contains { $0.title == "Project kickoff choices" },
            "точечная правка без research-фазы блок не получает")
    }

    @Test func finalProductIsDefaultUnlessUserAsksOtherwise() {
        let full = HarnessPromptQuality.interactiveQuestionsGuardrail.lowercased()
        let compact = HarnessPromptQuality.compactInteractiveQuestionsGuardrail.lowercased()
        for (name, text) in [("full", full), ("compact", compact)] {
            #expect(text.contains("final product"), "\(name): финальный продукт — дефолт")
            #expect(text.contains("unless the user explicitly"),
                    "\(name): исключение только по явному слову пользователя")
            #expect(text.contains("stub") || text.contains("pilot") || text.contains("prototype"),
                    "\(name): заглушки/пилот запрещены без явного запроса")
        }
    }
}
