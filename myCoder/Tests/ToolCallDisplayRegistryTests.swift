import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие остатков четырёх модулей: представление вызовов инструментов,
/// логику отображения сообщений, связи реестра проектов и отчёт о влиянии.
///
/// Входы: реальные JSON-аргументы, сообщения, записи реестра и отчёты.
/// Выходы: проверенные заголовки, секции аргументов, условия показа и
/// тексты связей.
@Suite("Тулы, отображение, реестр, влияние")
struct ToolCallDisplayRegistryTests {

    // MARK: - ToolCallPresentationLogic

    @Test("argumentSections: валидный JSON, не-JSON и вложенные строки")
    func argumentSections() {
        let sections = ToolCallPresentationLogic.argumentSections(
            from: #"{"path":"a.swift","limit":10,"nested":"{\"x\":1}"}"#)
        let keys = sections.map(\.key)
        #expect(keys.contains("path"))
        #expect(keys.contains("limit"))
        // Вложенный JSON форматируется, а не остаётся сырой строкой.
        let nested = sections.first { $0.key == "nested" }
        #expect(nested?.value.contains("\n") == true)
        #expect(nested?.value.contains("\"x\"") == true)

        // Не-JSON — одна секция «value» с исходным текстом.
        let plain = ToolCallPresentationLogic.argumentSections(from: "not json")
        #expect(plain.count == 1)
        #expect(plain.first?.key == "value")
        #expect(plain.first?.value == "not json")

        // Пустой объект — словарь без аргументов: секций нет.
        let empty = ToolCallPresentationLogic.argumentSections(from: "{}")
        #expect(empty.isEmpty)
    }

    @Test("title: все семейства инструментов")
    func titleFamilies() {
        // write/create
        #expect(ToolCallPresentationLogic.title(name: "write", args: #"{"path":"/tmp/a.swift"}"#)
            == "Writing a.swift")
        #expect(ToolCallPresentationLogic.title(name: "write", args: "{}") == "Writing code")
        #expect(ToolCallPresentationLogic.title(name: "create_file", args: #"{"file":"x.py"}"#)
            == "Writing x.py")
        // edit/patch
        #expect(ToolCallPresentationLogic.title(name: "edit", args: #"{"path":"/tmp/a.swift"}"#)
            == "Editing a.swift")
        #expect(ToolCallPresentationLogic.title(name: "patch", args: "{}") == "Editing code")
        // read
        #expect(ToolCallPresentationLogic.title(name: "read", args: #"{"path":"/tmp/a.swift"}"#)
            == "Reading a.swift")
        #expect(ToolCallPresentationLogic.title(name: "read", args: "{}") == "Reading file")
        // search
        #expect(ToolCallPresentationLogic.title(name: "grep", args: #"{"pattern":"TODO"}"#)
            == "Searching for TODO")
        #expect(ToolCallPresentationLogic.title(name: "search", args: "{}") == "Searching project")
        // shell/run
        #expect(ToolCallPresentationLogic.title(name: "bash", args: #"{"cmd":"ls -la"}"#)
            == "Running ls -la")
        #expect(ToolCallPresentationLogic.title(name: "run", args: "{}") == "Running command")
        // fetch
        #expect(ToolCallPresentationLogic.title(name: "fetch", args: #"{"url":"https://x.dev"}"#)
            == "Fetching https://x.dev")
        #expect(ToolCallPresentationLogic.title(name: "fetch", args: "{}") == "Fetching data")
        // task
        #expect(ToolCallPresentationLogic.title(name: "task", args: #"{"title":"Ship it"}"#)
            == "Ship it")
        #expect(ToolCallPresentationLogic.title(name: "task", args: "{}") == "Running task")
        // sleep/wait
        #expect(ToolCallPresentationLogic.title(name: "sleep", args: #"{"seconds":2}"#)
            .hasPrefix("⏳ Waiting "))
        #expect(ToolCallPresentationLogic.title(name: "wait", args: "{}") == "Waiting")
        // description fallback и нормализация имени
        #expect(ToolCallPresentationLogic.title(name: "custom_tool", args: #"{"description":"Do it"}"#)
            == "Do it")
        #expect(ToolCallPresentationLogic.title(name: "custom_tool", args: "{}")
            == "Custom Tool")
    }

    @Test("formattedResult: JSON форматируется, простой текст проходит как есть")
    func formattedResultFamilies() {
        let pretty = ToolCallPresentationLogic.formattedResult(#"{"b":1,"a":[1,2]}"#)
        #expect(pretty.contains("\n"))
        #expect(pretty.contains("\"a\""))
        #expect(pretty.range(of: "\"a\"")!.lowerBound < pretty.range(of: "\"b\"")!.lowerBound)
        // Не-JSON — возврат как есть.
        #expect(ToolCallPresentationLogic.formattedResult("просто текст") == "просто текст")
        #expect(ToolCallPresentationLogic.formattedResult("").isEmpty)
        // JSON-массив тоже форматируется.
        let array = ToolCallPresentationLogic.formattedResult(#"[{"x":1}]"#)
        #expect(array.contains("\n"))
        // Невалидный JSON-объект (не коллекция) — как есть.
        #expect(ToolCallPresentationLogic.formattedResult("123") == "123")
    }

    @Test("ToolCallArgumentSection: идентификатор — ключ")
    func argumentSectionID() {
        let section = ToolCallArgumentSection(key: "path", value: "a.swift")
        #expect(section.id == "path")
    }

    @Test("title: файловые, поисковые и плановые инструменты")
    func toolTitle() {
        let read = ToolCallPresentationLogic.title(
            name: "read", args: #"{"path":"/tmp/a.swift"}"#)
        #expect(read.contains("a.swift"))

        // Плановые инструменты сохраняют настоящее имя.
        let plan = ToolCallPresentationLogic.title(
            name: "todo_read", args: #"{"path":"/tmp/a.swift"}"#)
        #expect(plan.contains("todo_read"))

        // Неизвестный инструмент с не-JSON аргументами не падает.
        let unknown = ToolCallPresentationLogic.title(name: "weird", args: "oops")
        #expect(!unknown.isEmpty)
    }

    // MARK: - MessageDisplayLogic

    private func assistant(
        id: String = "m1",
        _ configure: (inout Message) -> Void = { _ in }
    ) -> Message {
        var message = Message(id: id, role: .assistant, content: "")
        configure(&message)
        return message
    }

    @Test("isThinkingOnly: только размышления — истина только для ассистента")
    func isThinkingOnly() {
        // Пустой ассистент с размышлением — «только размышления».
        let thinking = assistant { $0.reasoning = "думаю" }
        #expect(MessageDisplayLogic.isThinkingOnly(thinking))

        // Пользователь никогда «только размышления».
        let user = Message(id: "m2", role: .user, content: "привет")
        #expect(!MessageDisplayLogic.isThinkingOnly(user))

        // Видимый текст — не только размышления.
        let withText = assistant { $0.content = "ответ"; $0.reasoning = "думаю" }
        #expect(!MessageDisplayLogic.isThinkingOnly(withText))

        // Вызов инструмента — не только размышления.
        let toolCall = Message(id: "m3", role: .assistant, content: "", parts: [
            .toolCall(name: "read", args: "{}", result: nil, callID: "c1")
        ])
        #expect(!MessageDisplayLogic.isThinkingOnly(toolCall))

        // Счётчики токенов — не только размышления.
        let tokens = assistant { $0.tokensAdded = 5 }
        #expect(!MessageDisplayLogic.isThinkingOnly(tokens))

        // Пустой ассистент без размышлений — не «только размышления».
        #expect(!MessageDisplayLogic.isThinkingOnly(assistant()))
    }

    @Test("shouldDisplay: ассистент, пользователь и пустая оболочка")
    func shouldDisplay() {
        // Сообщения пользователя всегда показываются.
        #expect(MessageDisplayLogic.shouldDisplay(
            Message(id: "u1", role: .user, content: "привет")))

        // «Только размышления» с содержимым размышлений — показывается
        // (hasReasoningContent истина).
        let thinking = assistant { $0.reasoning = "думаю" }
        #expect(MessageDisplayLogic.shouldDisplay(thinking))

        // «Только размышления» без содержимого и стрима — скрывается.
        let bareThinking = assistant { $0.parts = [] }
        #expect(!MessageDisplayLogic.shouldDisplay(bareThinking))

        // «Только размышления» во время стрима — показывается.
        let streaming = assistant { $0.reasoning = "думаю"; $0.isStreaming = true }
        #expect(MessageDisplayLogic.shouldDisplay(streaming))

        // «Только размышления» с маркером шага — показывается.
        let step = assistant {
            $0.reasoning = "думаю"
            $0.parts = [.stepStart]
        }
        #expect(MessageDisplayLogic.shouldDisplay(step))

        // Пустая оболочка ассистента — скрывается.
        #expect(!MessageDisplayLogic.shouldDisplay(assistant()))

        // Ассистент с текстом — показывается.
        #expect(MessageDisplayLogic.shouldDisplay(assistant { $0.content = "ответ" }))
    }

    @Test("shouldDisplay(in:): избыточная стримящаяся оболочка")
    func shouldDisplayInMessages() {
        // Избыточная оболочка: тот же id, стриминг без ответа, за ним
        // следует содержательный ответ — оболочка скрывается.
        let shellID = "dup-\(UUID().uuidString.prefix(6))"
        let shell = assistant(id: shellID) { $0.isStreaming = true }
        let substantive = assistant(id: shellID) { $0.content = "ответ" }
        #expect(!MessageDisplayLogic.shouldDisplay(shell, in: [shell, substantive]))

        // Без последующего ответа оболочка показывается.
        #expect(MessageDisplayLogic.shouldDisplay(shell, in: [shell]))

        // Обычное стримящееся сообщение с видимым ответом — не оболочка.
        let streaming = assistant { $0.content = "ответ"; $0.isStreaming = true }
        #expect(MessageDisplayLogic.shouldDisplay(streaming, in: [streaming, substantive]))
        #expect(MessageDisplayLogic.shouldDisplay(streaming, in: []))
    }

    // MARK: - ProjectRegistryLogic

    @Test("relink(id:toNewPath:in:): один элемент переезжает")
    func registryRelink() {
        let original = ProjectRegistryEntry(
            path: "/tmp/old", name: "Old", lastOpenedAt: Date(timeIntervalSince1970: 100),
            defaultProviderID: "p1", defaultModelID: "m1", archivedAt: nil)
        let other = ProjectRegistryEntry(path: "/tmp/keep", name: "Keep")

        let relinked = ProjectRegistryLogic.relink(
            id: original.id, toNewPath: "/tmp/new/location", in: [original, other])

        #expect(relinked.count == 2)
        let moved = relinked.first { $0.id == ProjectRegistryEntry(path: "/tmp/new/location").id }
        #expect(moved != nil)
        #expect(moved?.path == ProjectRegistryEntry(path: "/tmp/new/location").id)
        #expect(moved?.name == "location")
        #expect(moved?.defaultProviderID == "p1")
        #expect(moved?.defaultModelID == "m1")
        #expect(moved?.lastOpenedAt == original.lastOpenedAt)

        // Остальная запись не тронута.
        #expect(relinked.contains(other))
    }

    @Test("relink(id:toNewPath:in:): неизвестный id — список без изменений")
    func registryRelinkUnknown() {
        let entries = [ProjectRegistryEntry(path: "/tmp/a", name: "A")]
        let result = ProjectRegistryLogic.relink(id: "nope", toNewPath: "/tmp/b",
                                                in: entries)
        #expect(result.count == 1)
        #expect(result.first?.path == entries.first?.path)
    }

    // MARK: - ImpactReport.section

    @Test("section: пустой отчёт честно сообщает о границах среза")
    func impactSectionEmpty() {
        let report = ImpactReport(triggers: [], affected: [], dependents: [], fates: [],
                                  order: [], questions: [], refs: [])
        let text = report.section().body
        #expect(text.contains("глубина"))
        #expect(text.contains("полнота графа не гарантирована"))
        #expect(text.contains("Ядро задачи не найдено в индексе"))
        #expect(text.contains("Подтверждённых связей"))
    }

    @Test("section: с признаками и ядром — перечисляет кандидатов")
    func impactSectionWithContent() {
        let symbol = CodeSymbol(path: "a.swift", name: "foo", kind: "func",
                            startLine: 10, endLine: 20)
        var report = ImpactReport(triggers: ["изменить foo"], affected: [symbol],
                                  dependents: [], fates: [], order: [],
                                  questions: [], refs: [])
        report.depthLimit = 3
        report.relationLimit = 7
        let text = report.section().body
        #expect(text.contains("Признаки изменения"))
        #expect(text.contains("foo"))
        #expect(text.contains("a.swift"))
        #expect(text.contains("глубина: 3"))
        #expect(text.contains("лимит связей: 7"))
        #expect(!text.contains("Ядро задачи не найдено"))
    }

    @Test("section: порядок, связи и вопросы")
    func impactSectionFull() {
        func dependency(_ name: String, path: String, source: String, target: String,
                        kind: CodeEdgeKind = .calls) -> ImpactDependency {
            var d = ImpactDependency(name: name, kind: "func", path: path,
                                     startLine: 12, endLine: 20, edge: kind,
                                     confidence: .exact, depth: 1, isTest: false)
            d.sourceLabel = source
            d.targetLabel = target
            return d
        }

        // Связь с метками и связь без них (→ путь+строка).
        let labelled = ImpactFate(
            dependency: dependency("run", path: "a.swift", source: "run", target: "load"),
            question: "Кто вызывает run?")
        var unlabelled = ImpactDependency(name: "helper", kind: "func",
                                         path: "b.swift", startLine: 5, endLine: 6,
                                         edge: .imports, confidence: .heuristic,
                                         depth: 2, isTest: true)
        unlabelled.isOutgoing = true
        let plain = ImpactFate(dependency: unlabelled, question: "Откуда импорт?")

        let report = ImpactReport(triggers: [], affected: [], dependents: [],
                                  fates: [labelled, plain],
                                  order: ["1. Прочитать a.swift", "2. Правка run"],
                                  questions: ["Проверь тесты"], refs: [])
        let text = report.section().body
        #expect(text.contains("Порядок работы"))
        #expect(text.contains("1. Прочитать a.swift"))
        #expect(text.contains("Связи и решение по каждой"))
        #expect(text.contains("run → load"))
        #expect(text.contains("b.swift:5 helper"))
        #expect(text.contains("heuristic"))
        #expect(text.contains("Вспомогательные вопросы"))
        #expect(text.contains("Проверь тесты"))
    }

    @Test("report: пустые входы и живой проект")
    func impactReportAttempt() throws {
        // Пустые параметры — nil без касания индекса.
        #expect(try ImpactAnalyzer.report(projectPath: "", message: "изменить", query: "q",
                                         records: []) == nil)
        #expect(try ImpactAnalyzer.report(projectPath: "/tmp/x", message: "  ",
                                         query: "q", records: []) == nil)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-impact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try CodeIndexStore.open(projectPath: root.path)
        // Живой вызов: индекса нет — отчёт строится на вопросе без доказательств.
        let report = try ImpactAnalyzer.report(projectPath: root.path,
                                              message: "изменить foo",
                                              query: "foo",
                                              records: [],
                                              depth: 2, maxDependents: 12)
        if let report {
            let text = report.section().body
            #expect(text.contains("доказательствами"))
        }
    }
}