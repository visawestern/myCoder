import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Классификация harness внутренней моделью (owner 2026-12-04): планировщик
/// называет состав модулей под задачу, хост сверяет его со словарем, добавляет
/// обязательные правила и собирает ход. Без классификации — каталог задачи.
@MainActor
@Suite("Harness classification by the internal planner")
struct HarnessPlannerClassificationTests {

    private let nativeRoute = SendRoute.mimoServe

    /// Готовый план так, как его вернул бы `InternalContextPlanner`.
    private func planned(_ intent: LocalQueryIntent,
                         _ modules: [TaskHarnessModule],
                         instructions: [String] = []) -> LocalQueryPlanResult {
        LocalQueryPlanResult(
            plan: LocalQueryPlan(intent: intent, terms: [], symbols: [], files: [],
                                 memoryTags: [], instructions: instructions,
                                 modules: modules),
            status: .local(model: "internal"), dropped: [])
    }

    /// Прогон планировщика с подменённым ответом модели.
    private func run(json: String, message: String) async -> LocalQueryPlanResult {
        let context = LocalPlannerContext(
            entities: [.init(kind: .file, path: "A.swift", name: "A.swift")],
            memoryTags: [])
        return await InternalContextPlanner.plan(message: message, context: context, complete: { _ in json })
    }

    // MARK: - Словарь и промпт

    @Test("Поле modules читается в любом регистре и с любым разделителем")
    func parserReadsModuleVocabulary() throws {
        let plan = try LocalQueryPlanParser.parse(
            #"{"intent":"fix","modules":["code_change","Interface","RESEARCH","code-change"],"terms":[]}"#)
        #expect(plan.modules == [.codeChange, .interface, .research])
    }

    @Test("Планировщик доводит отчёт о неизвестных модулях до протокола хода")
    func unknownModulesAreReportedNotObeyed() async {
        let result = await run(
            json: #"{"intent":"fix","modules":["code_change","teleport","myCoderStorage"],"terms":[]}"#,
            message: "исправь ошибку")
        #expect(result.plan?.modules == [.codeChange])
        #expect(result.dropped.contains("module:teleport"))
        // Правило репозитория модель включить не может — оно зависит от проекта.
        #expect(result.dropped.contains("module:myCoderStorage"))
    }

    @Test("Массив не-строк в modules — нарушение контракта, план отвергается")
    func wrongModuleTypeRejectsThePlan() {
        #expect(throws: LocalQueryPlanError.self) {
            try LocalQueryPlanParser.parse(#"{"intent":"fix","modules":[1,2],"terms":[]}"#)
        }
    }

    @Test("Промпт планировщика называет словарь модулей и правило выбора")
    func plannerPromptDescribesModuleVocabulary() {
        let prompt = LocalPlannerPromptBuilder.system
        #expect(prompt.contains("\"modules\""))
        for name in ["code_change", "analysis", "research", "interface", "media", "web"] {
            #expect(prompt.contains(name), "промпт должен называть модуль \(name)")
        }
        // В каждом ответе есть ровно одна из двух форм хода.
        #expect(prompt.contains("code_change OR analysis"))
    }

    @Test("Ответ модели с modules доходит до плана")
    func plannerAnswerCarriesModules() async {
        let result = await run(
            json: #"{"intent":"review","modules":["analysis"],"terms":[]}"#,
            message: "сделай ревью")
        #expect(result.plan?.modules == [.analysis])
        #expect(result.status == .local(model: "внутренняя модель"))
    }

    // MARK: - Сборка хоста

    @Test("Модель классифицирует ревью как чтение, даже если в тексте «сделай»")
    func plannerClassificationWinsOverCueWords() {
        let decision = TaskInstructionCatalog.harness(
            message: "сделай ревью изменений в ветке",
            localPlan: planned(.review, [.analysis]))
        #expect(!decision.changesCode)
        #expect(decision.modules == [.analysis])
        #expect(!decision.tools.contains(.editFile))
        #expect(!decision.tools.contains(.runCommand))
        #expect(decision.reason.contains("classified by the internal planner"))

        let prompt = TurnDelivery.systemInstruction(
            route: nativeRoute, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build,
            message: "сделай ревью изменений в ветке",
            localPlan: planned(.review, [.analysis]))
        #expect(prompt.contains("Modules: read-only analysis."))
        #expect(!prompt.contains("Code work pipeline"))
    }

    @Test("Модель добавляет модуль, которого нет в словах запроса")
    func plannerAddsModuleBeyondCueWords() {
        // Слова «кнопка/экран» в запросе нет — каталог не включил бы UI-конвейер.
        let decision = TaskInstructionCatalog.harness(
            message: "добавь экспорт настроек",
            localPlan: planned(.add, [.codeChange, .interface]))
        #expect(decision.modules.contains(.interface))
        #expect(decision.modules.contains(.codeChange))
    }

    @Test("Смешанный запрос: модель разрешает правки поверх интента объяснения")
    func plannerGrantsCodeChangeOnMixedRequest() {
        let decision = TaskInstructionCatalog.harness(
            message: "объясни как работает отправка",
            localPlan: planned(.explain, [.codeChange]))
        #expect(decision.changesCode)
        #expect(!decision.modules.contains(.analysis))
        #expect(decision.tools.contains(.editFile))
    }

    @Test("Интент правки не превращается в чтение ошибочной классификацией")
    func implementationIntentIsNotDowngraded() {
        let decision = TaskInstructionCatalog.harness(
            message: "исправь ошибку сериализации",
            localPlan: planned(.fix, [.analysis]))
        #expect(decision.changesCode)
        #expect(!decision.modules.contains(.analysis))
    }

    @Test("Правка и чтение вместе схлопываются в правку")
    func codeChangeAbsorbsAnalysis() {
        let decision = TaskInstructionCatalog.harness(
            message: "исправь ошибку",
            localPlan: planned(.fix, [.codeChange, .analysis]))
        #expect(decision.modules == [.codeChange])
    }

    @Test("Хост добавляет обязательные правила поверх классификации модели")
    func hostAddsMandatoryRules() {
        // Новая функция — фаза исследования (директива 2026-12-04).
        let add = TaskInstructionCatalog.harness(
            message: "добавь экспорт",
            localPlan: planned(.add, [.codeChange]))
        #expect(add.modules.contains(.research))
        // Медиа без веба не бывают: референсы ищутся в сети.
        let media = TaskInstructionCatalog.harness(
            message: "сделай модель",
            localPlan: planned(.add, [.codeChange, .media]))
        #expect(media.modules.contains(.web))
        // Правило единой базы — по маркеру репозитория, а не по мнению модели.
        let myCoder = TaskInstructionCatalog.harness(
            message: "исправь ошибку",
            localPlan: planned(.fix, [.codeChange]), isMyCoderProject: true)
        #expect(myCoder.modules.contains(.myCoderStorage))
    }

    @Test("Без классификации хост выводит состав из каталога и говорит об этом")
    func missingClassificationFallsBackToCatalog() {
        let result = LocalQueryPlanResult(
            plan: LocalQueryPlan(intent: .review, terms: [], symbols: [], files: [],
                                 memoryTags: [], instructions: []),
            status: .local(model: "internal"), dropped: [])
        let decision = TaskInstructionCatalog.harness(
            message: "сделай ревью изменений", localPlan: result)
        #expect(decision.source == .planner)
        #expect(!decision.changesCode)
        #expect(decision.reason.contains("did not classify the harness modules"))
    }

    @Test("Ключевые слова лишь дополняют классификацию модели, не отменяют её")
    func cueWordsOnlyComplementThePlanner() {
        // Модель назвала UI-конвейер, слова интерфейса в запросе отсутствуют;
        // и наоборот: модель не назвала веб, а запрос просит страницу.
        let withWeb = TaskInstructionCatalog.harness(
            message: "добавь страницу настроек",
            localPlan: planned(.add, [.codeChange]))
        #expect(withWeb.modules.contains(.interface))
        #expect(withWeb.modules.contains(.web))
    }
}
