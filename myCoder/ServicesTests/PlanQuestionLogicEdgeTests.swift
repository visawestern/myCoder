import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `PlanQuestionLogic`: парсинг tool/tool-invocation part,
/// вопросы без опций, options из словарей, stringInput из dict/array.
@Suite("Логика вопросов планировщика — граничные ветви")
struct PlanQuestionLogicEdgeTests {

    @Test("isQuestionTool: все формы имён")
    func questionToolNames() {
        for name in ["question", "ask_user", "askUserQuestion", "mcp__ask_user", "foo-askUserQuestion"] {
            #expect(PlanQuestionLogic.isQuestionTool(name), "имя \(name)")
        }
        #expect(!PlanQuestionLogic.isQuestionTool("read_file"))
    }

    @Test("parseOpenCodeToolPart: type=tool с state")
    func openCodeToolPart() {
        let part: [String: Any] = [
            "type": "tool", "tool": "ask_user", "callID": "c1",
            "state": ["status": "completed", "input": ["questions": [["question": "Q?", "options": ["a", "b"]]]],
                      "output": "done"] as [String: Any]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result?.toolName == "ask_user")
        #expect(result?.callID == "c1")
        #expect(result?.questions.count == 1)
        #expect(result?.isPending == false)
        #expect(result?.result == "done")
    }

    @Test("parseOpenCodeToolPart: type=tool без tool/callID — дефолты")
    func openCodeToolPartDefaults() {
        let part: [String: Any] = ["type": "tool", "state": ["status": "running"] as [String: Any]]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result?.toolName == "tool")
        #expect(result?.callID == nil)
        #expect(result?.isPending == true)
    }

    @Test("parseOpenCodeToolPart: tool-invocation с name и args")
    func toolInvocationPart() {
        let part: [String: Any] = [
            "type": "tool-invocation", "name": "ask_user", "id": "i1",
            "args": "{\"questions\":[{\"question\":\"Q?\",\"options\":[\"a\"]}]}",
            "result": "answer"
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result?.toolName == "ask_user")
        #expect(result?.callID == "i1")
        #expect(result?.questions.count == 1)
        #expect(result?.result == "answer")
    }

    @Test("parseOpenCodeToolPart: tool-call с input как массив словарей")
    func toolCallArrayInput() {
        let part: [String: Any] = [
            "type": "tool-call", "toolName": "ask_user",
            "input": [["question": "Q?", "options": ["a"]]] as [[String: Any]]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result?.questions.count == 1)
    }

    @Test("parseOpenCodeToolPart: неизвестный type → nil")
    func unknownPartType() {
        #expect(PlanQuestionLogic.parseOpenCodeToolPart(["type": "text"]) == nil)
        #expect(PlanQuestionLogic.parseOpenCodeToolPart([:]) == nil)
    }

    @Test("questions(fromArguments): вопросы без опций отбрасываются")
    func questionsWithoutOptions() {
        let empty = PlanQuestionLogic.questions(fromArguments: ["question": "Q?"])
        #expect(empty.isEmpty)
        let withOptions = PlanQuestionLogic.questions(fromArguments: [
            "question": "Q?", "options": #"["a","b"]"#, "multiple": "true"
        ])
        #expect(withOptions.count == 1)
        #expect(withOptions[0].allowsMultiple)
    }

    @Test("parseQuestionsArray: options как массив словарей с label/title/description")
    func optionsFromDictionaries() {
        let raw: [[String: Any]] = [[
            "question": "Q?",
            "options": [["label": "A", "description": "desc"],
                        ["title": "B"],
                        ["description": "no label"]] as [[String: Any]]
        ]]
        let questions = PlanQuestionLogic.parseQuestionsArray(raw)
        #expect(questions.count == 1)
        #expect(questions[0].options.count == 2)
        #expect(questions[0].options[0].label == "A")
        #expect(questions[0].options[0].description == "desc")
        #expect(questions[0].options[1].label == "B")
    }
}
