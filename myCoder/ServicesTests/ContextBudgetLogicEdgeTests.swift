import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `ContextBudgetLogic.usedTokens`: подсчёт токенов по частям
/// сообщения с сохранённым compiledContext (reasoning/toolCall/image/steps) и
/// сообщения после него. Чистая логика.
@Suite("Бюджет контекста — подсчёт токенов по частям")
struct ContextBudgetLogicEdgeTests {

    private func message(_ role: MessageRole, _ content: String,
                         parts: [MessagePartContent] = []) -> Message {
        Message(role: role, content: content, parts: parts, isFinished: true)
    }

    @Test("usedTokens: без compiledContext — обычный подсчёт")
    func withoutCompiledContext() {
        let msgs = [message(.user, "hello"), message(.assistant, "world")]
        let tokens = ContextBudgetLogic.usedTokens(messages: msgs)
        #expect(tokens > 0)
    }

    @Test("usedTokens: compiledContext + reasoning/toolCall/image/steps")
    func compiledContextParts() {
        let withPack = message(.assistant, "", parts: [
            .compiledContext(String(repeating: "c", count: 200)),
            .reasoning(String(repeating: "r", count: 100)),
            .toolCall(name: "read_file", args: #"{"path":"a"}"#, result: "file body", callID: "c1"),
            .image(base64: "AAAA", mimeType: "image/png"),
            .stepStart,
            .stepFinish,
            .routeInfo(chips: ["Model: X"]),
            .text("visible text")
        ])
        let tokens = ContextBudgetLogic.usedTokens(messages: [withPack])
        #expect(tokens > 0)
    }

    @Test("usedTokens: toolCall без result")
    func toolCallWithoutResult() {
        let withPack = message(.assistant, "", parts: [
            .compiledContext("ctx"),
            .toolCall(name: "grep", args: "{}", result: nil, callID: nil)
        ])
        #expect(ContextBudgetLogic.usedTokens(messages: [withPack]) > 0)
    }

    @Test("usedTokens: сообщения после compiledContext тоже считаются")
    func messagesAfterCompiledContext() {
        let withPack = message(.assistant, "", parts: [.compiledContext("ctx")])
        let after = message(.user, String(repeating: "x", count: 300))
        let before = ContextBudgetLogic.usedTokens(messages: [withPack])
        let withAfter = ContextBudgetLogic.usedTokens(messages: [withPack, after])
        #expect(withAfter > before)
    }

    @Test("usedTokens: только text part в compiledContext-сообщении")
    func textPartInCompiledMessage() {
        let withPack = message(.assistant, "", parts: [.compiledContext("ctx"), .text("hello")])
        #expect(ContextBudgetLogic.usedTokens(messages: [withPack]) > 0)
    }
}
