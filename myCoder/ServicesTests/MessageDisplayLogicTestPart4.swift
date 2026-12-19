import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("PlanQuestionLogic extended")
struct PlanQuestionLogicExtendedTests {

    // MARK: isQuestionTool

    @Test("isQuestionTool returns true for 'question'")
    func isQuestionToolExact() {
        #expect(PlanQuestionLogic.isQuestionTool("question"))
    }

    @Test("isQuestionTool returns true for 'askUserQuestion'")
    func isQuestionToolAskUserQuestion() {
        #expect(PlanQuestionLogic.isQuestionTool("askUserQuestion"))
    }

    @Test("isQuestionTool returns true for 'ask_user'")
    func isQuestionToolAskUser() {
        #expect(PlanQuestionLogic.isQuestionTool("ask_user"))
    }

    @Test("isQuestionTool returns true for names ending with 'ask_user'")
    func isQuestionToolSuffixAskUser() {
        #expect(PlanQuestionLogic.isQuestionTool("my_custom_ask_user"))
    }

    @Test("isQuestionTool returns false for 'write'")
    func isQuestionToolFalseForWrite() {
        #expect(!PlanQuestionLogic.isQuestionTool("write"))
    }

    @Test("isQuestionTool returns false for 'read'")
    func isQuestionToolFalseForRead() {
        #expect(!PlanQuestionLogic.isQuestionTool("read"))
    }

    @Test("isQuestionTool is case-insensitive")
    func isQuestionToolCaseInsensitive() {
        #expect(PlanQuestionLogic.isQuestionTool("Question"))
        #expect(PlanQuestionLogic.isQuestionTool("ASK_USER"))
    }

    @Test("isQuestionTool handles hyphenated names")
    func isQuestionToolHyphenToUnderscore() {
        #expect(PlanQuestionLogic.isQuestionTool("ask-user-question"))
    }

    // MARK: parseQuestionAskedEvent

    @Test("parseQuestionAskedEvent returns request when properties are valid")
    func parseValidEvent() {
        let properties: [String: JSONValue] = [
            "requestID": "req-1",
            "sessionID": "ses-123",
            "questions": [
                ["question": "What next?", "options": [["label": "Option A"]]]
            ]
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result != nil)
        #expect(result?.requestID == "req-1")
        #expect(result?.sessionID == "ses-123")
        #expect(result?.questions.count == 1)
    }

    @Test("parseQuestionAskedEvent returns nil when requestID is missing")
    func parseEventMissingRequestID() {
        let properties: [String: JSONValue] = [
            "sessionID": "ses-123",
            "questions": [["question": "What?"]]
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result == nil)
    }

    @Test("parseQuestionAskedEvent returns nil when requestID is empty")
    func parseEventEmptyRequestID() {
        let properties: [String: JSONValue] = [
            "requestID": "",
            "questions": [["question": "What?"]]
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result == nil)
    }

    @Test("parseQuestionAskedEvent returns nil when questions array is empty")
    func parseEventEmptyQuestions() {
        let properties: [String: JSONValue] = [
            "requestID": "req-1",
            "questions": []
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result == nil)
    }

    @Test("parseQuestionAskedEvent returns nil when questions are missing")
    func parseEventMissingQuestions() {
        let properties: [String: JSONValue] = [
            "requestID": "req-1"
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result == nil)
    }

    @Test("parseQuestionAskedEvent defaults sessionID to empty string")
    func parseEventDefaultSessionID() {
        let properties: [String: JSONValue] = [
            "requestID": "req-1",
            "questions": [["question": "What?"]]
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result?.sessionID == "")
    }

    @Test("parseQuestionAskedEvent parses multiple questions")
    func parseEventMultipleQuestions() {
        let properties: [String: JSONValue] = [
            "requestID": "req-1",
            "questions": [
                ["question": "First", "multiple": true],
                ["question": "Second"]
            ]
        ]
        let result = PlanQuestionLogic.parseQuestionAskedEvent(properties: properties)
        #expect(result?.questions.count == 2)
        #expect(result?.questions[0].allowsMultiple == true)
        #expect(result?.questions[1].allowsMultiple == false)
    }

    // MARK: hasPendingQuestions

    @Test("hasPendingQuestions returns true when question tool call has no result")
    func hasPendingQuestionsTrue() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "question", args: #"{"questions":[{"question":"Pick one?"}]}"#, result: nil, callID: "c1")
        ]
        #expect(PlanQuestionLogic.hasPendingQuestions(in: parts))
    }

    @Test("hasPendingQuestions returns false when question tool call has result")
    func hasPendingQuestionsFalseWhenResolved() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "question", args: "{}", result: "Answered", callID: "c1")
        ]
        #expect(!PlanQuestionLogic.hasPendingQuestions(in: parts))
    }

    @Test("hasPendingQuestions returns false for non-question tool call")
    func hasPendingQuestionsFalseForNonQuestion() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "write", args: "{}", result: nil, callID: "c1")
        ]
        #expect(!PlanQuestionLogic.hasPendingQuestions(in: parts))
    }

    @Test("hasPendingQuestions returns false when parts are empty")
    func hasPendingQuestionsEmptyParts() {
        #expect(!PlanQuestionLogic.hasPendingQuestions(in: []))
    }

    @Test("hasPendingQuestions returns true for tool named 'question' regardless of args")
    func hasPendingQuestionsNameCheck() {
        // The name "question" triggers true even without parsable questions
        let parts: [MessagePartContent] = [
            .toolCall(name: "question", args: "{}", result: nil, callID: "c1")
        ]
        #expect(PlanQuestionLogic.hasPendingQuestions(in: parts))
    }

    @Test("hasPendingQuestions returns false when ask_user tool has result")
    func hasPendingQuestionsAskUserWithResult() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "askUserQuestion", args: #"{"questions":[{"question":"Confirm?"}]}"#, result: "yes", callID: "c1")
        ]
        #expect(!PlanQuestionLogic.hasPendingQuestions(in: parts))
    }

    // MARK: parseQuestions

    @Test("parseQuestions extracts questions from JSON with questions key")
    func parseQuestionsFromDict() {
        let json = #"{"questions":[{"question":"What color?","options":[{"label":"Red"},{"label":"Blue"}]}]}"#
        let questions = PlanQuestionLogic.parseQuestions(from: json)
        #expect(questions.count == 1)
        #expect(questions[0].prompt == "What color?")
        #expect(questions[0].options.count == 2)
        #expect(questions[0].options[0].label == "Red")
    }

    @Test("parseQuestions handles JSON array directly")
    func parseQuestionsFromArray() {
        let json = #"[{"question":"First?"},{"question":"Second?"}]"#
        let questions = PlanQuestionLogic.parseQuestions(from: json)
        #expect(questions.count == 2)
    }

    @Test("parseQuestions returns empty for invalid JSON")
    func parseQuestionsInvalidJSON() {
        let questions = PlanQuestionLogic.parseQuestions(from: "not json")
        #expect(questions.isEmpty)
    }

    @Test("parseQuestions returns empty for empty JSON")
    func parseQuestionsEmptyJSON() {
        let questions = PlanQuestionLogic.parseQuestions(from: "{}")
        #expect(questions.isEmpty)
    }

    @Test("parseQuestions filters out entries without prompt")
    func parseQuestionsSkipsNoPrompt() {
        let json = #"{"questions":[{"question":"Valid"},{"header":"No prompt"}]}"#
        let questions = PlanQuestionLogic.parseQuestions(from: json)
        #expect(questions.count == 1)
        #expect(questions[0].prompt == "Valid")
    }

    // MARK: upsertToolCall

    @Test("upsertToolCall adds new tool call when no matching callID or name")
    func upsertToolCallAppends() {
        var parts: [MessagePartContent] = [.text("hello")]
        PlanQuestionLogic.upsertToolCall(&parts, name: "read", args: "{}", result: "ok", callID: "c1")
        #expect(parts.count == 2)
        if case .toolCall(let name, _, _, _) = parts[1] {
            #expect(name == "read")
        }
    }

    @Test("upsertToolCall updates existing tool call by callID")
    func upsertToolCallUpdatesByCallID() {
        var parts: [MessagePartContent] = [
            .toolCall(name: "read", args: "{}", result: nil, callID: "c1")
        ]
        PlanQuestionLogic.upsertToolCall(&parts, name: "read", args: "{}", result: "file content", callID: "c1")
        #expect(parts.count == 1)
        if case .toolCall(_, _, let result, _) = parts[0] {
            #expect(result == "file content")
        }
    }

    @Test("upsertToolCall updates existing tool call by name when no callID")
    func upsertToolCallUpdatesByName() {
        var parts: [MessagePartContent] = [
            .toolCall(name: "write", args: "{}", result: nil, callID: nil)
        ]
        PlanQuestionLogic.upsertToolCall(&parts, name: "write", args: #"{"path":"/f"}"#, result: "done", callID: nil)
        #expect(parts.count == 1)
        if case .toolCall(_, let args, let result, _) = parts[0] {
            #expect(args == #"{"path":"/f"}"#)
            #expect(result == "done")
        }
    }

    @Test("upsertToolCall prefers callID matching over name matching")
    func upsertToolCallPrefersCallID() {
        var parts: [MessagePartContent] = [
            .toolCall(name: "read", args: "{}", result: nil, callID: "c1"),
            .toolCall(name: "write", args: "{}", result: nil, callID: "c2")
        ]
        // Update by callID "c1" — should update read, not write
        PlanQuestionLogic.upsertToolCall(&parts, name: "read", args: "new args", result: "new result", callID: "c1")
        #expect(parts.count == 2)
        // First part (callID "c1") should be updated — it's the read call
        if case .toolCall(let name, let args, let result, let callID) = parts[0] {
            #expect(name == "read")
            #expect(args == "new args")
            #expect(result == "new result")
            #expect(callID == "c1")
        } else {
            #expect(Bool(false), "Expected .toolCall")
        }
        // Second part unchanged
        if case .toolCall(_, _, let result, let callID) = parts[1] {
            #expect(result == nil)
            #expect(callID == "c2")
        }
    }

    // MARK: parseOpenCodeToolPart

    @Test("parseOpenCodeToolPart parses tool type with input dict")
    func parseOpenCodeToolPartToolType() {
        let part: [String: JSONValue] = [
            "type": "tool",
            "tool": "read",
            "callID": "c1",
            "state": [
                "status": "completed",
                "input": ["path": "/tmp/file.txt"],
                "output": "file content"
            ]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result != nil)
        #expect(result?.toolName == "read")
        #expect(result?.callID == "c1")
        #expect(result?.isPending == false)
        #expect(result?.result == "file content")
    }

    @Test("parseOpenCodeToolPart parses tool-invocation type")
    func parseOpenCodeToolPartInvocationType() {
        let part: [String: JSONValue] = [
            "type": "tool-invocation",
            "toolName": "write",
            "callID": "c2",
            "input": #"{"path":"/f.txt"}"#,
            "result": "done"
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result != nil)
        #expect(result?.toolName == "write")
        #expect(result?.callID == "c2")
        #expect(result?.isPending == false)
        #expect(result?.result == "done")
    }

    @Test("parseOpenCodeToolPart returns nil for unknown type")
    func parseOpenCodeToolPartUnknownType() {
        let part: [String: JSONValue] = ["type": "unknown"]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result == nil)
    }

    @Test("parseOpenCodeToolPart returns nil when type is missing")
    func parseOpenCodeToolPartMissingType() {
        let part: [String: JSONValue] = ["tool": "read"]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result == nil)
    }

    @Test("parseOpenCodeToolPart marks pending when status is running")
    func parseOpenCodeToolPartPending() {
        let part: [String: JSONValue] = [
            "type": "tool",
            "tool": "search",
            "state": ["status": "running"]
        ]
        let result = PlanQuestionLogic.parseOpenCodeToolPart(part)
        #expect(result?.isPending == true)
        #expect(result?.result == nil)
    }

    // MARK: buildReplyAnswers / formatAnswers

    @Test("buildReplyAnswers builds labels from selections")
    func buildReplyAnswers() {
        let questions = [
            PlanQuestion(id: "q-0", header: "Q1", prompt: "Pick one", options: [
                PlanQuestionOption(id: "opt-0", label: "A", description: ""),
                PlanQuestionOption(id: "opt-1", label: "B", description: "")
            ], allowsMultiple: false)
        ]
        let selections = ["q-0": Set(["opt-1"])]
        let result = PlanQuestionLogic.buildReplyAnswers(questions: questions, selections: selections, otherTexts: [:])
        #expect(result.count == 1)
        #expect(result[0] == ["B"])
    }

    @Test("buildReplyAnswers includes other text when provided")
    func buildReplyAnswersWithOther() {
        let questions = [
            PlanQuestion(id: "q-0", header: "Q1", prompt: "Pick one", options: [
                PlanQuestionOption(id: "opt-0", label: "A", description: "")
            ], allowsMultiple: false)
        ]
        let result = PlanQuestionLogic.buildReplyAnswers(
            questions: questions,
            selections: [:],
            otherTexts: ["q-0": "Custom answer"]
        )
        #expect(result[0] == ["Custom answer"])
    }

    @Test("buildReplyAnswers returns empty array for unanswered question")
    func buildReplyAnswersEmpty() {
        let questions = [
            PlanQuestion(id: "q-0", header: "Q1", prompt: "Pick", options: [
                PlanQuestionOption(id: "opt-0", label: "A", description: "")
            ], allowsMultiple: false)
        ]
        let result = PlanQuestionLogic.buildReplyAnswers(questions: questions, selections: [:], otherTexts: [:])
        #expect(result[0].isEmpty)
    }

    @Test("formatAnswers formats selected answers as string")
    func formatAnswers() {
        let questions = [
            PlanQuestion(id: "q-0", header: "Q1", prompt: "Color?", options: [
                PlanQuestionOption(id: "opt-0", label: "Red", description: ""),
                PlanQuestionOption(id: "opt-1", label: "Blue", description: "")
            ], allowsMultiple: true)
        ]
        let selections = ["q-0": Set(["opt-0", "opt-1"])]
        let result = PlanQuestionLogic.formatAnswers(questions, selections: selections)
        #expect(result == "Answers:\n- Color?: Red, Blue")
    }

    @Test("formatAnswers shows 'Other' when no selection made")
    func formatAnswersOther() {
        let questions = [
            PlanQuestion(id: "q-0", header: "Q1", prompt: "Color?", options: [
                PlanQuestionOption(id: "opt-0", label: "Red", description: "")
            ], allowsMultiple: false)
        ]
        let result = PlanQuestionLogic.formatAnswers(questions, selections: [:])
        #expect(result == "Answers:\n- Color?: Other")
    }
}
