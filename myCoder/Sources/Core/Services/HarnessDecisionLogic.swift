import Foundation

package enum HarnessDecisionLogic {

    /// - Input: интент запроса.
    /// - Output: true, когда интент сам по себе означает правку кода.
    /// - What: реализация/рефактор/отладка требуют правок, остальные нет.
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
    /// - What: перечисляет названия модулей через запятую.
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
    /// - Input: модули хода и доступен ли субагент.
    /// - Output: инструменты чтения/поиска/графа/LSP/статусов git и вопросов.
    /// - What: только безопасные инструменты; task добавляется по флагу.
    /// - Dependencies: нет (чистая функция).
    package static func readOnlyTools(modules: Set<TaskHarnessModule>,
                              allowSubagents: Bool = false) -> [WebEmulatedTool] {
        var tools: Set<WebEmulatedTool> = [
            .readFile, .listDir, .grep, .glob, .codeSearch, .readSymbol, .lsp,
            .gitStatus, .gitDiff, .gitLog, .skill, .askUser
        ]
        if needsWebLookup(modules) { tools.formUnion([.webSearch, .webFetch]) }
        if needsBrowser(modules) { tools.insert(.browserFetch) }
        // Ревьюер-субагент — тоже инструмент task, даже в read-only ходе.
        if allowSubagents { tools.insert(.task) }
        return ordered(tools)
    }

    /// - Input: признаки запроса и текущий набор инструментов.
    /// - Output: набор с инструментами, которые запрос назвал явно.
    /// - What: git-мутации и браузер/веб включаются словами запроса, даже
    ///   если классификатор их не выбрал (книга, п. 2.3).
    /// - Dependencies: `TaskHarnessCues`.
    package static func forcedTools(cues: TaskHarnessCues,
                                    current: [WebEmulatedTool]) -> [WebEmulatedTool] {
        var tools = Set(current)
        if cues.gitMutation {
            tools.formUnion([.gitBranch, .gitCheckout, .gitCommit, .gitPush, .gitPull])
        }
        if cues.web {
            tools.formUnion([.browserFetch, .webFetch, .webSearch])
        }
        return ordered(tools)
    }

    /// - Input: инструкции, имена инструментов доступного набора.
    /// - Output: все отсутствующие инструменты в порядке каталога.
    /// - What: различает имена и общие слова вроде task или skill. Перечень
    ///   исключений описывает границу, а не требование вызвать инструмент.
    /// - Dependencies: WebEmulatedTool, TaskHarnessCues, NSRegularExpression.
    package static func missingTools(requiredBy rules: [String], tools: [WebEmulatedTool]) -> [WebEmulatedTool] {
        guard Set(tools).count < WebEmulatedTool.allCases.count else { return [] }
        let text = rules.joined(separator: "\n").split(separator: "\n")
            .filter { !$0.hasPrefix("Not in this turn's contract:") }
            .joined(separator: "\n").lowercased()
        var referenced = Set<WebEmulatedTool>()
        if TaskHarnessCues.mentionsDelegate(in: text) { referenced.insert(.task) }
        let tokens = text.split { !$0.isLetter && !$0.isNumber && $0 != "_" }
        for token in tokens where token.contains("_") {
            if let tool = WebEmulatedTool(rawValue: String(token)) { referenced.insert(tool) }
        }
        for match in namedTool.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let range = Range(match.range(at: 1), in: text),
               let tool = WebEmulatedTool(rawValue: String(text[range])) {
                referenced.insert(tool)
            }
        }
        return ordered(referenced.subtracting(tools))
    }

    // В примере JSON «<task text>» описывает аргумент, а не имя тулзы.
    // Угловая форма — ссылка только перед концом тега или атрибутом с «=».
    // «Use the task description» — обычный текст, «use the task tool» — вызов.
    private static let namedTool = try! NSRegularExpression(pattern: #"""
        (?x)
        (?: [`"«“‘] | '(?=[a-z]+') | <(?=[a-z]+(?:\h*/?>|\h+[a-z_:][a-z0-9_:.-]*\h*=))
          | \b(?:tool|function|инструмент|функция)\h*[:=]\h*
          | \b(?=[a-z]+(?:\(|\h+(?:tool|function)\b))
          | \b(?:use|call|invoke|via|with|through|используй(?:те)?|вызови(?:те)?|примени(?:те)?|через)\s+
            (?: (?:the\h+)?(?:tool|function|инструмент|функцию)\h+
              | the\h+(?=[a-z]+\h+(?:tool|function)\b) )?
        )
        ([a-z][a-z0-9]*)\b
        """#)

    /// Добавить недостающие инструменты, сохранив канонический порядок.
    ///
    /// - Input: правила хода и инструменты.
    /// - Output: инструменты плюс всё, что правила требуют.
    /// - What: восстанавливает согласованность контракта (п. 1.4).
    /// - Dependencies: `missingTools`, `ordered`.
    package static func addingMissingTools(requiredBy rules: [String],
                                           to tools: [WebEmulatedTool]) -> [WebEmulatedTool] {
        let missing = missingTools(requiredBy: rules, tools: tools)
        guard !missing.isEmpty else { return tools }
        return ordered(Set(tools).union(missing))
    }

    /// - Input: инструменты хода.
    /// - Output: `standard`, если все укладываются в стандартный профиль,
    ///   иначе `full`.
    /// - What: выбирает минимальный профиль, покрывающий набор.
    /// - Dependencies: `HarnessProfile.standard.tools`.
    package static func profile(for tools: [WebEmulatedTool]) -> HarnessProfile {
        let standard = Set(HarnessProfile.standard.tools)
        return tools.allSatisfy { standard.contains($0) } ? .standard : .full
    }

    /// - Input: интент, источник решения, признаки хода и пояснения.
    /// - Output: одна строка причины выбора — её видит модель и зритель контекста.
    /// - What: склеивает классификацию, источник, режим и заметки.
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

    /// - Input: модули хода.
    /// - Output: true, если нужны веб-поиск или загрузка страниц.
    /// - What: исследование, веб и медиа требуют веб-инструментов.
    /// - Dependencies: `TaskHarnessModule`.
    private static func needsWebLookup(_ modules: Set<TaskHarnessModule>) -> Bool {
        modules.contains(.research) || modules.contains(.web) || modules.contains(.media)
    }

    /// - Input: модули хода.
    /// - Output: true, если нужен браузер.
    /// - What: веб и медиа требуют браузера, исследование нет.
    /// - Dependencies: `TaskHarnessModule`.
    private static func needsBrowser(_ modules: Set<TaskHarnessModule>) -> Bool {
        modules.contains(.web) || modules.contains(.media)
    }

    /// - Input: набор инструментов.
    /// - Output: инструменты в каноническом порядке `allCases`.
    /// - What: порядок не зависит от порядка вставки в Set.
    /// - Dependencies: `WebEmulatedTool.allCases`.
    private static func ordered(_ tools: Set<WebEmulatedTool>) -> [WebEmulatedTool] {
        WebEmulatedTool.allCases.filter { tools.contains($0) }
    }
}
