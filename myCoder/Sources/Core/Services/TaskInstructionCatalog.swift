import Foundation

/// Deterministic "how to do this kind of task" instructions picked by the
/// prompt text (owner design 2026-11-04: «сборщик контента подбирает
/// инструкции как правильно делать ту или иную задачу согласно промпту»).
///
/// The internal model's own instructions (`LocalQueryPlan.instructions`)
/// win when present; this catalog is the floor for turns without an
/// internal model, so guidance never disappears just because the planner
/// fell back. Bounded, deduped, no invention: every entry is a procedure,
/// never a claim about the codebase.
///
/// С 2026-12-04 каталог заодно решает, какой harness уходит в ход:
/// `harness(message:localPlan:…)` превращает запрос в `HarnessDecision`
/// (модули правил, инструменты, инструкции). Решает хост, а не модель по
/// совету в очередном абзаце промпта: правило, не отправленное в этом
/// ходе, модель из прошлого сообщения не подтянет.
package enum TaskInstructionCatalog {

    package static let maxInstructions = 6

    // MARK: - Intent

    /// Keyword classification of the request into the fixed intent
    /// vocabulary. Deterministic; unknown → `.other` (no instructions —
    /// inventing guidance for an unclear request is worse than none).
    ///
    /// - Input: текст запроса пользователя.
    /// - Output: один из `LocalQueryIntent`.
    /// - What: порядок проверок важен. Explain идёт первым: «объясни почему
    ///   падает» — это не задача чинить. Дальше рефакторинг, фикс, тесты и
    ///   новая функция; исследование и ревью — последними, чтобы «исследуй
    ///   и исправь» остался правкой. Смешанный запрос («объясни и почини»)
    ///   спасается на уровне модулей harness, а не перестановкой порядка.
    /// - Dependencies: нет (чистая функция).
    package static func intent(for message: String) -> LocalQueryIntent {
        let lower = message.lowercased()
        func has(_ cues: [String]) -> Bool { cues.contains { lower.contains($0) } }

        if has(["объясни", "расскажи про", "расскажи как", "как работает",
                "почему происходит", "what is", "how does", "explain"]) {
            return .explain
        }
        if has(["рефактор", "отрефактор", "переделай", "перенеси", "перепиши",
                "замени", "переструктури", "refactor", "restructure",
                "migrate", "deprecate", "больше не нужен", "устарел"]) {
            return .refactor
        }
        // Fix beats test: "почини падающий тест" is a fix, "напиши тест" is not.
        if has(["исправ", "почин", "фикс", "баг", "падает", "ошибк", "не работает",
                "сломал", "fix", "bug", "broken", "crash", "fails", "failing"]) {
            return .fix
        }
        if has(["тест", "тесты", "покрой", "юнит-", "unit test", "add tests",
                "напиши тест", "тестир"]) {
            return .test
        }
        // «Измени экран» — запрос на новое поведение: у него контракт
        // (тест раньше кода), а не «поведение не меняется» как у рефакторинга.
        if has(["добав", "сделай новый", "новая функци", "реализуй", "внедри",
                "add ", "implement", "create a", "создай",
                "измени", "поменяй", "change the", "update the"]) {
            return .add
        }
        if has(["исследуй", "исследов", "research", "investigate", "сравни",
                "compare", "анализ", "изучи", "изучение", "look into", "find out"]) {
            return .research
        }
        if has(["ревью", "review", "аудит", "audit", "разбор"]) {
            return .review
        }
        return .other
    }

    // MARK: - Instructions

    /// The procedures for the turn. Empty for `.other` — honest silence
    /// instead of generic filler.
    ///
    /// - Input: интент запроса и его текст (для предметных дополнений).
    /// - Output: до `maxInstructions` уникальных строк-процедур.
    /// - What: ядро процедур по интенту плюс дополнения по доменам запроса
    ///   (браузер, хранение, интерфейс).
    /// - Dependencies: нет (чистая функция).
    package static func instructions(for intent: LocalQueryIntent, message: String) -> [String] {
        let core: [String]
        switch intent {
        case .fix:
            core = [
                "Сначала воспроизведи проблему тестом — красный тест до правок.",
                "Чини корень, а не симптом: найди место, где ломается инвариант, а не там, где оно видно.",
                "После правки прогони затронутые тесты; регрессию закрой новым тестом."
            ]
        case .refactor:
            core = [
                "Поведение не меняется: перед переносом зафиксируй текущее поведение тестами-страховкой.",
                "Пройди по каждой связи и зависимости изменяемого кода: обнови всех потребителей, прежде чем менять ядро.",
                "Проверь, не стал ли старый механизм мёртвым кодом: UI-разделы, настройки и документация, ссылающиеся на него, удали вместе с ним.",
                "Между шагами прогоняй затронутые тесты; в конце — полный selftest."
            ]
        case .test:
            core = [
                "Пиши тест раньше кода: сначала красный, потом реализация до зелёного.",
                "Покрой регрессию и граничные случаи; тест должен падать по причине, а не по таймауту.",
                "Не мокай то, что проверяешь; мок только для внешних границ."
            ]
        case .add:
            core = [
                "TDD: контракт-тест раньше реализации.",
                "Проведи новую функцию до конца: код, вызов из UI/настроек, реестр возможностей и документация должны узнать о ней.",
                "Не оставляй переключателей-заглушек: либо функция работает, либо её нет."
            ]
        case .explain:
            core = [
                "Отвечай по коду проекта, указывая файл и строку для каждого утверждения.",
                "Не выдумывай API и поведение: чего нет в коде — того нет в ответе."
            ]
        case .research:
            core = [
                "Разбей вопрос на допущения и к каждому подбери источник: код или доки проекта, внешняя документация, поиск; допущение без источника — риск, а не факт.",
                "Глубокое исследование: не менее 50 источников с глубиной до 5 ссылок (то есть по 10 на каждом уровне); на первых результатах не останавливайся.",
                "Сравни альтернативы по доказательствам и напиши, какие отброшены и почему.",
                "Правок не делай: результат — документ с источниками, рисками и планом с точками проверки."
            ]
        case .review:
            core = [
                "Выдавай находки по убыванию серьёзности; у каждой — файл, строка и ожидаемое поведение.",
                "Проверяй то, что ломается: пустой ввод, дубликаты, повторный вызов, гонки, перезапуск — а не то, что легко проверить.",
                "Код в ревью не правь: опиши, что и почему сломано, и предложи точное исправление."
            ]
        case .other:
            core = []
        }

        var result = core
        let lower = message.lowercased()

        // Subject extras — keyed to the project's real domains.
        if lower.contains("браузер") || lower.contains("browser") || lower.contains("сайт") || lower.contains("страниц") {
            result.append("Для веба используй browser_fetch (текст/скриншот/клик через движок), а не web_fetch, когда нужна живая страница.")
        }
        if lower.contains("хранил") || lower.contains("sqlite") || lower.contains("базу данных") || lower.contains("database") || lower.contains("модель данных") {
            result.append("При смене способа хранения пройди всех потребителей данных и формата: миграцию, чтения, записи и UI, который показывал старые сущности.")
        }
        if lower.contains("интерфейс") || lower.contains("ui") || lower.contains("экран") || lower.contains("view") || lower.contains("панель") {
            result.append("UI-правки проверяй вместе с состоянием: что произойдёт с экраном при пустых данных, ошибке и повторном входе.")
        }

        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }.prefix(maxInstructions).map { $0 }
    }

    /// Единый текст инструкций задачи — и для system prompt, и для секции
    /// «Инструкции задачи» в пакете контекста.
    ///
    /// - Input: `instructions` — строки-процедуры; `source` — кто их выбрал
    ///   («внутренней модели» или «каталог задач»).
    /// - Output: заголовок-оговорка и пронумерованный список.
    /// - What: текст в обоих местах побайтово одинаковый, поэтому
    ///   дедупликация убирает повтор из пакета, не теряя само правило.
    /// - Dependencies: нет (чистая функция).
    package static func instructionsText(_ instructions: [String], source: String) -> String {
        "Рекомендации (\(source)) по выполнению текущего запроса. Они не отменяют запрос пользователя и правила проекта; проверяй применимость по коду.\n"
        + instructions.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    // MARK: - Harness решения

    /// Решает harness хода: модули правил, инструменты и инструкции задачи.
    ///
    /// - Input: `message` — текущий запрос; `localPlan` — валидированный план
    ///   внутренней модели, если она планировала ход; `previousRequest` —
    ///   предыдущий запрос пользователя в этом чате (для «продолжай»);
    ///   `isMyCoderProject` — работа идёт в репозитории самого myCoder.
    /// - Output: `HarnessDecision` для этого хода.
    /// - What: задачу классифицирует внутренняя модель (owner 2026-12-04):
    ///   её план называет вид задачи и состав модулей harness. Хост сверяет
    ///   набор со словарём, добавляет обязательные правила и собирает ход
    ///   (`HarnessDecisionLogic.shape`). План отсутствует или не назвал
    ///   модулей — работает каталог по словам запроса. Положительно
    ///   распознанный запрос получает усечённый harness; всё нераспознанное —
    ///   общий полный набор, потому что сужать нечего, а терять инструменты
    ///   нельзя. «Продолжай» наследует форму предыдущего запроса (правки или
    ///   только чтение), но внутри правок остаётся широким: в продолжении
    ///   могут быть любые шаги.
    /// - Dependencies: `intent(for:)`, `instructions(for:message:)`,
    ///   `TaskHarnessCues`, `HarnessDecisionLogic.shape` (чистые функции).
    package static func harness(message: String,
                        localPlan: LocalQueryPlanResult? = nil,
                        previousRequest: String? = nil,
                        isMyCoderProject: Bool = false) -> HarnessDecision {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = localPlan?.plan
        guard !text.isEmpty || plan != nil else {
            return general(isMyCoderProject: isMyCoderProject, reason:
                "no request text and no planner plan: nothing to classify, so the full rule set is sent")
        }
        let previous = previousRequest?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let continuation = TaskHarnessCues.isContinuation(text) && !previous.isEmpty
        let subject = continuation ? previous : text
        let intent = plan?.intent ?? Self.intent(for: subject)
        guard intent != .other else {
            return general(isMyCoderProject: isMyCoderProject, reason:
                "request not recognised as a known task kind, so the full rule set is sent")
        }

        let cues = TaskHarnessCues(message: subject)
        let plannerInstructions = plan?.instructions ?? []
        let usesPlannerInstructions = !plannerInstructions.isEmpty
        let shape = HarnessDecisionLogic.shape(
            intent: intent, classified: plan?.modules ?? [], cues: cues,
            continuation: continuation, isMyCoderProject: isMyCoderProject)
        let modules = shape.modules
        let implementation = shape.implementation
        let notes = shape.notes

        let tools = implementation
            ? HarnessDecisionLogic.codeTools(
                modules: modules,
                allowGitMutation: cues.gitMutation || continuation,
                allowSubagents: intent == .refactor || continuation)
            : HarnessDecisionLogic.readOnlyTools(modules: modules)
        let source: HarnessDecisionSource = plan != nil ? .planner : .catalog
        return HarnessDecision(
            intent: intent,
            profile: HarnessDecisionLogic.profile(for: tools),
            modules: modules,
            instructions: usesPlannerInstructions
                ? plannerInstructions
                : instructions(for: intent, message: text),
            usesPlannerInstructions: usesPlannerInstructions,
            source: source,
            reason: HarnessDecisionLogic.reason(
                intent: intent, source: source, continuation: continuation,
                implementation: implementation, notes: notes),
            isGeneral: false,
            tools: tools)
    }

    /// Общий (не суженный) harness: полный набор правил и инструментов.
    ///
    /// - Input: `isMyCoderProject` — добавлять ли правило единой базы;
    ///   `reason` — почему запрос не сужался.
    /// - Output: `HarnessDecision` со всеми инструментами.
    /// - What: единственная честная форма для неясного запроса — ничего не
    ///   терять. Правило единой базы по-прежнему только для myCoder.
    /// - Dependencies: `WebEmulatedTool.allCases`.
    package static func general(isMyCoderProject: Bool, reason: String) -> HarnessDecision {
        var modules: Set<TaskHarnessModule> = [.codeChange, .research, .interface, .media, .web]
        if isMyCoderProject { modules.insert(.myCoderStorage) }
        return HarnessDecision(
            intent: .other, profile: .full, modules: modules, instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: reason,
            isGeneral: true, tools: WebEmulatedTool.allCases)
    }

    /// Признак репозитория самого myCoder: правило единой базы относится к
    /// его архитектуре хранения и чужим проектам не нужно.
    ///
    /// - Input: корень проекта и файловая система (инъекция для тестов).
    /// - Output: true, когда в корне лежат `Package.swift` и маркер пакета
    ///   `myCoder/Sources/Services/MyCoderPaths.swift`.
    /// - What: проверяет структуру пакета, а не имя папки: папка `myCoder`
    ///   может назаться так же где угодно, а маркер однозначен.
    /// - Dependencies: `FileManager`.
    package static func isMyCoderRepository(projectRoot: String,
                                    fileManager: FileManager = .default) -> Bool {
        guard !projectRoot.isEmpty else { return false }
        let root = URL(fileURLWithPath: projectRoot, isDirectory: true)
        // MyCoderPaths.swift живёт в Core с раунда 1 модулизации; старый путь
        // Services проверяем для совместимости со старыми копиями репозитория.
        return fileManager.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
            && (fileManager.fileExists(
                    atPath: root.appendingPathComponent("myCoder/Sources/Core/MyCoderPaths.swift").path)
                || fileManager.fileExists(
                    atPath: root.appendingPathComponent("myCoder/Sources/Services/MyCoderPaths.swift").path))
    }
}

// MARK: - Типы решения

/// Условные части harness, которые хост включает в ход под конкретный запрос.
package enum TaskHarnessModule: String, CaseIterable, Equatable, Sendable {
    /// Анализ только для чтения: объяснение, исследование, ревью.
    case analysis
    /// Правки кода: TDD, ≤600 строк, атомарные задачи, 100% покрытие, ревью качества.
    case codeChange
    /// Фаза исследования перед задачей крупнее точечной правки.
    case research
    /// UI-конвейер: истории пользователя, таблица функций, повторные проверки.
    case interface
    /// 2D/3D-объекты и игры: референсы, лицензии, согласование.
    case media
    /// Веб: поиск, страницы, браузер.
    case web
    /// Правило единой базы — только для репозитория самого myCoder.
    case myCoderStorage

    /// - Input: нет.
    /// - Output: подпись модуля для строки `Modules:` в промпте.
    /// - Dependencies: нет.
    package var label: String {
        switch self {
        case .analysis: return "read-only analysis"
        case .codeChange: return "code change"
        case .research: return "research phase"
        case .interface: return "interface pipeline"
        case .media: return "media creation"
        case .web: return "web"
        case .myCoderStorage: return "myCoder storage"
        }
    }

    /// Имя модуля в ответе внутренней модели.
    ///
    /// - Input: строка из поля `modules`.
    /// - Output: модуль словаря или nil для незнакомого имени.
    /// - What: регистр и разделители не важны (`code_change`, `codeChange`,
    ///   `code-change`). `myCoderStorage` модель выбрать не может: правило
    ///   зависит от репозитория, а не от задачи, и хост добавляет его сам.
    /// - Dependencies: нет (чистая функция).
    package static func named(_ raw: String) -> TaskHarnessModule? {
        let key = raw.lowercased().filter(\.isLetter)
        return TaskHarnessModule.allCases.first {
            $0 != .myCoderStorage && $0.rawValue.lowercased().filter(\.isLetter) == key
        }
    }
}

/// Кто определил вид задачи в этом ходе.
package enum HarnessDecisionSource: String, Equatable, Sendable {
    /// Валидированный план внутренней модели.
    case planner
    /// Детерминированный каталог по словам запроса.
    case catalog
}

/// Решение хоста о harness одного хода: какие модули правил, инструменты и
/// инструкции задачи уходят модели. Каждый ход самодостаточен: решение
/// собирается заново и между ходами не хранится.
package struct HarnessDecision: Equatable, Sendable {
    package let intent: LocalQueryIntent
    /// Верхняя граница набора инструментов по ширине (`standard`/`full`).
    package let profile: HarnessProfile
    package let modules: Set<TaskHarnessModule>
    package let instructions: [String]
    /// Инструкции дала внутренняя модель; иначе — каталог задач.
    package let usesPlannerInstructions: Bool
    package let source: HarnessDecisionSource
    package let reason: String
    /// Полный набор без сужения: запрос не распознан.
    package let isGeneral: Bool
    package let tools: [WebEmulatedTool]

    /// - Input: нет.
    /// - Output: кто выбрал инструкции («внутренней модели» / «каталог задач»).
    /// - Dependencies: нет.
    package var instructionSource: String {
        usesPlannerInstructions ? "внутренней модели" : "каталог задач"
    }

    /// - Input: нет.
    /// - Output: true, когда в ходе разрешены правки кода.
    /// - Dependencies: нет.
    package var changesCode: Bool { modules.contains(.codeChange) }

    /// - Input: нет.
    /// - Output: краткая подпись решения для журнала и заголовка harness.
    /// - Dependencies: `HarnessDecisionLogic.moduleLabels`.
    package var summary: String {
        "harness: \(intent.rawValue) · \(profile.rawValue) · \(source.rawValue) · "
            + HarnessDecisionLogic.moduleLabels(modules)
    }
package init(intent: LocalQueryIntent, profile: HarnessProfile, modules: Set<TaskHarnessModule>, instructions: [String], usesPlannerInstructions: Bool, source: HarnessDecisionSource, reason: String, isGeneral: Bool, tools: [WebEmulatedTool]) {
    self.intent = intent
    self.profile = profile
    self.modules = modules
    self.instructions = instructions
    self.usesPlannerInstructions = usesPlannerInstructions
    self.source = source
    self.reason = reason
    self.isGeneral = isGeneral
    self.tools = tools
}
}

/// Чистая арифметика решения: наборы инструментов, профиль и текст причины.
package enum HarnessDecisionLogic {

    /// - Input: интент запроса.
    /// - Output: true, когда интент сам по себе означает правку кода.
    /// - Dependencies: нет.
    package static func isImplementation(_ intent: LocalQueryIntent) -> Bool {
        switch intent {
        case .fix, .add, .test, .refactor: return true
        case .explain, .research, .review, .other: return false
        }
    }

    /// Форма хода после классификации: модули правил и разрешены ли правки.
    package struct Shape: Equatable, Sendable {
        package let modules: Set<TaskHarnessModule>
        package let implementation: Bool
        package let notes: [String]

        package init(modules: Set<TaskHarnessModule>, implementation: Bool, notes: [String]) {
            self.modules = modules
            self.implementation = implementation
            self.notes = notes
        }

    }

    /// Сводит классификацию модели, интент и признаки запроса в форму хода.
    ///
    /// - Input: `intent` — вид задачи; `classified` — модули, названные
    ///   внутренней моделью (пусто — она состав не называла); `cues` —
    ///   признаки текста запроса; `continuation` — «продолжай»;
    ///   `isMyCoderProject` — репозиторий самого myCoder.
    /// - Output: модули хода, флаг правок и пояснения для строки причины.
    /// - What: классификация модели — основа; ключевые слова лишь дополняют
    ///   её (модель могла не назвать интерфейс или веб). Хост правит набор:
    ///   интент правки нельзя превратить в чтение, правка поглощает чтение,
    ///   новая функция и рефакторинг получают фазу исследования (директива
    ///   2026-12-04), медиа — веб, а правило единой базы зависит от
    ///   репозитория, не от задачи.
    /// - Dependencies: `isImplementation`.
    package static func shape(intent: LocalQueryIntent,
                      classified: [TaskHarnessModule],
                      cues: TaskHarnessCues,
                      continuation: Bool,
                      isMyCoderProject: Bool) -> Shape {
        var modules = Set(classified)
        var notes: [String] = []
        if classified.isEmpty {
            notes.append("the planner did not classify the harness modules; they are derived from the request")
        } else {
            notes.append("harness modules classified by the internal planner")
        }

        // Без классификации модели смешанный запрос («объясни и почини»)
        // узнаёт по императиву правки в тексте.
        let implementation = isImplementation(intent) || modules.contains(.codeChange)
            || (classified.isEmpty && cues.implementation)
        if implementation {
            modules.remove(.analysis)
            modules.insert(.codeChange)
        } else {
            modules.remove(.codeChange)
            modules.insert(.analysis)
        }

        switch intent {
        case .refactor, .add:
            // Директива 2026-12-04: фаза исследования обязательна перед любой
            // задачей крупнее точечной правки. Новая функция и рефакторинг —
            // не точечная правка.
            modules.insert(.research)
            notes.append("research phase: the task is larger than a point fix")
        case .research:
            modules.insert(.research)
            notes.append("research phase: the request is a research task")
        case .fix, .test:
            if modules.contains(.research) {
                notes.append("research phase: named for this task or it spans more than one step")
            } else if cues.nonTrivial {
                modules.insert(.research)
                notes.append("research phase: the request spans more than one step")
            } else {
                notes.append("no research phase: looks like a point fix")
            }
        default:
            break
        }
        if continuation, implementation {
            // Продолжение многошаговой работы: без исследования можно
            // потерять то, что было решено раньше.
            modules.insert(.research)
            notes.append("continuation of a code task")
        }
        if implementation, cues.interface || modules.contains(.interface) {
            modules.insert(.interface)
            notes.append("UI pipeline: the request touches the interface")
        }
        if cues.media || modules.contains(.media) {
            modules.insert(.media)
            notes.append("media pipeline: a 2D/3D object or game is requested")
        }
        if cues.web || intent == .research || modules.contains(.media) {
            modules.insert(.web)
            notes.append("web tools: sources, pages or references are needed")
        }
        if isMyCoderProject, implementation || intent == .refactor {
            modules.insert(.myCoderStorage)
            notes.append("shared-database rule: this is the myCoder repository")
        }
        return Shape(modules: modules, implementation: implementation, notes: notes)
    }

    /// - Input: модуль правила.
    /// - Output: подпись для строки `Modules:`; порядок — как в `allCases`.
    /// - Dependencies: нет.
    package static func moduleLabels(_ modules: Set<TaskHarnessModule>) -> String {
        TaskHarnessModule.allCases.filter { modules.contains($0) }.map(\.label)
            .joined(separator: ", ")
    }

    /// Инструменты правки кода: постоянное ядро разработки плюс доменные
    /// инструменты по модулям хода.
    ///
    /// - Input: модули хода; `allowGitMutation` — менять ли историю git;
    ///   `allowSubagents` — доступен ли субагент.
    /// - Output: инструменты в порядке `WebEmulatedTool.allCases`.
    /// - What: ядро (чтение/поиск/правки/команды/статусы git/чек-лист/LSP/
    ///   вопросы/скиллы) есть всегда; поиск и страницы — для исследования и
    ///   веба; браузер — для веба и медиа; мутации git и субагент — по флагу.
    /// - Dependencies: `HarnessProfile.standard.tools`.
    package static func codeTools(modules: Set<TaskHarnessModule>,
                          allowGitMutation: Bool,
                          allowSubagents: Bool) -> [WebEmulatedTool] {
        var tools = Set(HarnessProfile.standard.tools)
        tools.formUnion([.gitLog, .skill, .askUser, .lsp, .taskCreate, .taskList, .taskUpdate])
        if needsWebLookup(modules) { tools.formUnion([.webSearch, .webFetch]) }
        if needsBrowser(modules) { tools.insert(.browserFetch) }
        if allowGitMutation {
            tools.formUnion([.gitBranch, .gitCheckout, .gitCommit, .gitPush, .gitPull])
        }
        if allowSubagents { tools.insert(.task) }
        return ordered(tools)
    }

    /// Инструменты только для чтения: ни записи, ни правок, ни команд.
    ///
    /// - Input: модули хода.
    /// - Output: инструменты чтения/поиска/графа/LSP/статусов git и вопросов.
    /// - Dependencies: нет (чистая функция).
    package static func readOnlyTools(modules: Set<TaskHarnessModule>) -> [WebEmulatedTool] {
        var tools: Set<WebEmulatedTool> = [
            .readFile, .listDir, .grep, .glob, .codeSearch, .readSymbol, .lsp,
            .gitStatus, .gitDiff, .gitLog, .skill, .askUser
        ]
        if needsWebLookup(modules) { tools.formUnion([.webSearch, .webFetch]) }
        if needsBrowser(modules) { tools.insert(.browserFetch) }
        return ordered(tools)
    }

    /// - Input: инструменты хода.
    /// - Output: `standard`, если все укладываются в стандартный профиль,
    ///   иначе `full`.
    /// - Dependencies: `HarnessProfile.standard.tools`.
    package static func profile(for tools: [WebEmulatedTool]) -> HarnessProfile {
        let standard = Set(HarnessProfile.standard.tools)
        return tools.allSatisfy { standard.contains($0) } ? .standard : .full
    }

    /// - Input: интент, источник решения, признаки хода и пояснения.
    /// - Output: одна строка причины выбора — её видит модель и зритель контекста.
    /// - Dependencies: нет.
    package static func reason(intent: LocalQueryIntent, source: HarnessDecisionSource,
                       continuation: Bool, implementation: Bool, notes: [String]) -> String {
        var parts = ["request classified as \(intent.rawValue) by the \(source == .planner ? "internal planner" : "task catalog")"]
        if continuation { parts.append("continuation of the previous request") }
        parts.append(implementation ? "code change allowed" : "read-only: no code change requested")
        parts.append(contentsOf: notes)
        return parts.joined(separator: "; ")
    }

    /// Предыдущий запрос пользователя в чате — опора для «продолжай».
    ///
    /// - Input: прежние ходы чата и текст текущего запроса.
    /// - Output: последний законченный ответ пользователя, не совпадающий с
    ///   текущим текстом; nil — такого нет.
    /// - What: текущее сообщение в историю ещё не входило, но сравнение с ним
    ///   страхует от повторной отправки того же текста.
    /// - Dependencies: нет (чистая функция).
    package static func previousRequest(turns: [ChatHistoryBuilder.Turn], current: String) -> String? {
        let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
        return turns.last(where: {
            $0.role == "user" && $0.isFinished
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.content.trimmingCharacters(in: .whitespacesAndNewlines) != text
        })?.content
    }

    private static func needsWebLookup(_ modules: Set<TaskHarnessModule>) -> Bool {
        modules.contains(.research) || modules.contains(.web) || modules.contains(.media)
    }

    private static func needsBrowser(_ modules: Set<TaskHarnessModule>) -> Bool {
        modules.contains(.web) || modules.contains(.media)
    }

    private static func ordered(_ tools: Set<WebEmulatedTool>) -> [WebEmulatedTool] {
        WebEmulatedTool.allCases.filter { tools.contains($0) }
    }
}
