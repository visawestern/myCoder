import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Покрытие остатков двух модулей: разбор tool-part и вопросов
/// (`PlanQuestionLogic`) и жизненный цикл локального провайдера
/// (`LocalProviderLogic`/`LocalProviderConfig`/`AutoDetectStatusText`).
///
/// Входы: словари частей OpenCode/Anthropic-вызова, JSON-строки аргументов,
/// изолированный дом UserDefaults и уникальный UserDefaults-идентификатор.
/// Выходы: проверенные результаты разбора, состояние хранилища и тексты
/// автоопределения.
@MainActor
@Suite("PlanQuestionLogic и LocalProvider — остатки")
struct PlanQuestionLocalProviderExtraTests {

    private func makeDefaults() -> UserDefaults {
        TestDefaults("local-extra")
    }

    // MARK: - parseOpenCodeToolPart

    @Test("parseOpenCodeToolPart: тип tool — состояние, вход и вопросы")
    func parseOpenCodeToolPartToolState() throws {
        let part: [String: JSONValue] = [
            "type": "tool",
            "tool": "question",
            "callID": "call-1",
            "state": [
                "status": "running",
                // `questions` — уже разобранный массив словарей: именно эту
                // форму читает parseQuestions(from: argsJSON).
                "input": ["questions": [["header": "Scope", "prompt": "MVP?",
                                        "options": ["yes", "no"]]]]
            ]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        let parsed = try #require(result)
        #expect(parsed.toolName == "question")
        #expect(parsed.callID == "call-1")
        #expect(parsed.isPending)
        #expect(parsed.result == nil)
        #expect(parsed.questions.count == 1)
        #expect(parsed.questions.first?.prompt == "MVP?")
        #expect(parsed.argsJSON.contains("questions"))
    }

    @Test("parseOpenCodeToolPart: тип tool — завершённое состояние с output")
    func parseOpenCodeToolPartCompleted() throws {
        let part: [String: JSONValue] = [
            "type": "tool",
            "tool": "read",
            "state": ["status": "completed", "output": "file body"]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        let parsed = try #require(result)
        #expect(parsed.toolName == "read")
        #expect(!parsed.isPending)
        #expect(parsed.result == "file body")
        #expect(parsed.callID == nil)
        #expect(parsed.argsJSON == "{}")
    }

    @Test("parseOpenCodeToolPart: tool без state — вход из part")
    func parseOpenCodeToolPartInputFallback() throws {
        let part: [String: JSONValue] = [
            "type": "tool",
            "tool": "edit",
            "id": "call-2",
            "input": ["file": "a.swift"]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        let parsed = try #require(result)
        #expect(parsed.callID == "call-2")
        #expect(parsed.argsJSON.contains("a.swift"))
        #expect(parsed.isPending)
    }

    @Test("parseOpenCodeToolPart: tool-invocation и tool-call")
    func parseOpenCodeToolPartInvocation() throws {
        let invocation: [String: JSONValue] = [
            "type": "tool-invocation",
            "toolName": "bash",
            "callID": "call-3",
            "args": #"{"cmd":"ls"}"#,
            "result": "ok"
        ]
        let parsed = try #require(PlanQuestionLogic.parseOpenCodeToolPart(invocation))
        #expect(parsed.toolName == "bash")
        #expect(parsed.callID == "call-3")
        #expect(!parsed.isPending)
        #expect(parsed.result == "ok")

        // tool-call: имя из name, вход из arguments, без result — pending.
        let call: [String: JSONValue] = [
            "type": "tool-call",
            "name": "grep",
            "id": "call-4",
            "arguments": #"{"q":"todo"}"#
        ]
        let parsedCall = try #require(PlanQuestionLogic.parseOpenCodeToolPart(call))
        #expect(parsedCall.toolName == "grep")
        #expect(parsedCall.callID == "call-4")
        #expect(parsedCall.argsJSON.contains("todo"))
        #expect(parsedCall.isPending)

        // Вопросы внутри аргументов tool-invocation.
        let question: [String: JSONValue] = [
            "type": "tool-invocation",
            "toolName": "question",
            "input": #"{"questions":[{"prompt":"Which db?","options":["SQLite"],"header":"DB"}]}"#
        ]
        let parsedQuestion = try #require(PlanQuestionLogic.parseOpenCodeToolPart(question))
        #expect(parsedQuestion.questions.count == 1)
        #expect(parsedQuestion.questions.first?.prompt == "Which db?")
        #expect(parsedQuestion.questions.first?.options.first?.label == "SQLite")
    }

    @Test("parseOpenCodeToolPart: input как строка и варианты-словари")
    func parseOpenCodeToolPartStringInput() throws {
        // Вход — JSON-строка: stringInput используется как argsJSON.
        let part: [String: JSONValue] = [
            "type": "tool-invocation",
            "toolName": "question",
            "input": #"{"questions":[{"prompt":"Какая БД?","options":"SQLite, Postgres"}]}"#
        ]
        let parsed = try #require(PlanQuestionLogic.parseOpenCodeToolPart(part))
        #expect(parsed.questions.count == 1)
        #expect(parsed.questions.first?.prompt == "Какая БД?")
        // CSV-строка в options для tool-part не разбирается (пусто) — эта
        // форма распознаётся только в вопросах из аргументов ask_user.
        #expect(parsed.questions.first?.options.isEmpty == true)
        #expect(parsed.argsJSON.contains("SQLite"))

        // Вопросы с вариантами-словарями (label/description) — путь
        // parseOptions(Any?) для словарей.
        let rich: [String: JSONValue] = [
            "type": "tool",
            "tool": "question",
            "state": ["input": ["questions": [[
                "prompt": "Что выбрать?",
                "options": [
                    ["label": "A", "description": "первый"],
                    ["title": "B"],
                    ["label": ""]
                ]
            ]]]]
        ]
        let parsedRich = try #require(PlanQuestionLogic.parseOpenCodeToolPart(rich))
        #expect(parsedRich.questions.count == 1)
        #expect(parsedRich.questions.first?.options.count == 2)
        #expect(parsedRich.questions.first?.options.first?.label == "A")
        #expect(parsedRich.questions.first?.options.first?.description == "первый")

        // Массив вместо словаря не приводится к входам — аргументы пустые
        // (поведение зафиксировано: tool-ветка читает только [String: Any]).
        let arrayInput: [String: JSONValue] = [
            "type": "tool",
            "tool": "question",
            "state": ["input": [["prompt": "Первый", "options": ["x"]],
                                ["prompt": "Второй", "options": ["y"]]]]
        ]
        let parsedArray = try #require(PlanQuestionLogic.parseOpenCodeToolPart(arrayInput))
        #expect(parsedArray.questions.isEmpty)
        #expect(parsedArray.argsJSON == "{}")
    }

    @Test("parseOpenCodeToolPart: неизвестный и отсутствующий тип")
    func parseOpenCodeToolPartUnknown() throws {
        #expect(PlanQuestionLogic.parseOpenCodeToolPart(["type": "text", "text": "hi"]) == nil)
        #expect(PlanQuestionLogic.parseOpenCodeToolPart(["text": "hi"]) == nil)
    }

    // MARK: - questions(fromArguments:)

    @Test("questions(fromArguments): ветки questions, question+options и отказы")
    func questionsFromArguments() throws {
        // Ветка questions.
        let withArray = PlanQuestionLogic.questions(fromArguments: [
            "questions": #"[{"header":"H","prompt":"P","options":["a","b"]}]"#
        ])
        #expect(withArray.count == 1)

        // Ветка question+options (CSV), одиночный выбор.
        let csv = PlanQuestionLogic.questions(fromArguments: [
            "question": "Pick one", "options": "SQLite, Postgres"
        ])
        #expect(csv.count == 1)
        #expect(csv.first?.id == "q-0")
        #expect(csv.first?.header == "Question 1")
        #expect(csv.first?.prompt == "Pick one")
        #expect(csv.first?.allowsMultiple == false)
        #expect(csv.first?.options.map(\.label) == ["SQLite", "Postgres"])

        // Явный header и множественный выбор.
        let multi = PlanQuestionLogic.questions(fromArguments: [
            "question": "Pick many", "options": "a,b", "header": "Choices", "multiSelect": "true"
        ])
        #expect(multi.first?.allowsMultiple == true)
        #expect(multi.first?.header == "Choices")

        // Пустые / отсутствующие аргументы — пустой список.
        #expect(PlanQuestionLogic.questions(fromArguments: [:]).isEmpty)
        #expect(PlanQuestionLogic.questions(fromArguments: ["questions": "  "]).isEmpty)
        #expect(PlanQuestionLogic.questions(fromArguments: ["question": "  "]).isEmpty)
        #expect(PlanQuestionLogic.questions(fromArguments: ["question": "P"]).isEmpty)
        // question без options.
        #expect(PlanQuestionLogic.questions(fromArguments: ["question": "P", "options": " "]).isEmpty)
    }

    @Test("parseOptions(String): JSON, CSV, дубликаты и пусто")
    func parseOptionsString() {
        let json = PlanQuestionLogic.parseOptions(#"["one","two"]"#)
        #expect(json.map(\.label) == ["one", "two"])

        let csv = PlanQuestionLogic.parseOptions(" one , two ")
        #expect(csv.map(\.label) == ["one", "two"])
        #expect(csv.map(\.id) == ["o-0", "o-1"])

        // Регистр сохраняется как есть — строковый разбор не нормализует.
        let dupes = PlanQuestionLogic.parseOptions("Yes, yes, YES")
        #expect(dupes.map(\.label) == ["Yes", "yes", "YES"])

        // Мусор и пустая строка.
        #expect(PlanQuestionLogic.parseOptions("").isEmpty)
        #expect(PlanQuestionLogic.parseOptions(",,,").isEmpty)
    }

    // MARK: - Local provider store

    @Test("LocalProviderLogic: save/load/update/remove/isEnabled/setEnabled")
    func localProviderLifecycle() throws {
        let defaults = makeDefaults()
        let base = LocalProviderConfig(id: "l1", kind: .ollama, port: 11434,
                                      isEnabled: true, models: ["m1"])
        LocalProviderLogic.save([base], defaults: defaults)
        let loaded = LocalProviderLogic.load(defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == "l1")
        #expect(loaded.first?.displayName == "Ollama local"
                || loaded.first?.displayName == base.displayName)

        LocalProviderLogic.update(LocalProviderConfig(id: "l1", kind: .ollama,
                                                     port: 11434, isEnabled: true,
                                                     models: ["m1", "m2"]),
                                 defaults: defaults)
        #expect(LocalProviderLogic.load(defaults: defaults).first?.models == ["m1", "m2"])

        #expect(LocalProviderLogic.isEnabled(id: "l1", defaults: defaults))
        #expect(!LocalProviderLogic.isEnabled(id: "missing", defaults: defaults))

        LocalProviderLogic.setEnabled(id: "l1", isEnabled: false, defaults: defaults)
        #expect(!LocalProviderLogic.isEnabled(id: "l1", defaults: defaults))

        LocalProviderLogic.setEnabled(id: "missing", isEnabled: true, defaults: defaults)
        #expect(LocalProviderLogic.isEnabled(id: "missing", defaults: defaults) == false)

        // providerOptions: includeDisabled = false excludes disabled.
        let options = LocalProviderLogic.providerOptions(from: LocalProviderLogic.load(defaults: defaults))
        #expect(options.isEmpty)
        let all = LocalProviderLogic.providerOptions(
            from: LocalProviderLogic.load(defaults: defaults), includeDisabled: true)
        #expect(all.count == 1)
        #expect(all.first?.id == "l1")

        LocalProviderLogic.remove(id: "l1", defaults: defaults)
        #expect(LocalProviderLogic.load(defaults: defaults).isEmpty)
    }

    @Test("LocalProviderLogic.removeModel: новый провайдер — no-op")
    func localProviderRemoveModel() {
        let defaults = makeDefaults()
        LocalProviderLogic.removeModel("m1", from: "missing", defaults: defaults)
        #expect(LocalProviderLogic.load(defaults: defaults).isEmpty)

        LocalProviderLogic.save([
            LocalProviderConfig(id: "l2", kind: .ollama, port: 1, isEnabled: true,
                               models: ["a", "b"])
        ], defaults: defaults)
        LocalProviderLogic.removeModel("a", from: "l2", defaults: defaults)
        #expect(LocalProviderLogic.load(defaults: defaults).first?.models == ["b"])
    }

    @Test("LocalProviderConfig: декодирование устаревших черновиков")
    func localProviderDecoding() throws {
        let json = """
        {"id":"l9","kind":"ollama","host":"127.0.0.1","port":11434,"isEnabled":true,
        "models":["m1"]}
        """
        let config = try JSONDecoder().decode(LocalProviderConfig.self,
                                             from: Data(json.utf8))
        #expect(config.id == "l9")
        #expect(config.kind == .ollama)
        #expect(config.isEnabled)
        #expect(config.models == ["m1"])
        // Поля, добавленные позже, получают значения по умолчанию.
        #expect(config.openCodeProviderID == "opencode")
        #expect(config.username.isEmpty)
    }

    @Test("LocalProviderConfig: порт по умолчанию по виду провайдера")
    func localProviderDefaultPorts() {
        #expect(LocalProviderConfig(id: "a", kind: .ollama).port == 11434)
        #expect(LocalProviderConfig(id: "b", kind: .openCode).port == 4096)
        #expect(LocalProviderConfig(id: "c", kind: .strata).port == 8399)
    }

    // MARK: - AutoDetectStatusText

    @Test("AutoDetectStatusText: все тексты автоопределения")
    func autoDetectStatusText() {
        #expect(AutoDetectStatusText.nothingDetected(host: "localhost", port: 11434)
            == "Nothing detected at localhost:11434. Add manually below.")
        #expect(AutoDetectStatusText.cancelled().contains("cancelled"))

        let info = DetectedProviderInfo(kind: .ollama, baseURL: "http://localhost:11434",
                                       models: ["m1"])
        #expect(AutoDetectStatusText.confirmed(info, host: "localhost", port: 11434)
            .contains("localhost:11434"))
    }
}