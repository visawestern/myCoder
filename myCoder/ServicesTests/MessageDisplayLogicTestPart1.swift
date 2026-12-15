import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("MessageRole enum")
struct MessageRoleTests {

    @Test("MessageRole has user case")
    func userCase() {
        let role = MessageRole.user
        #expect(role == .user)
    }

    @Test("MessageRole has assistant case")
    func assistantCase() {
        let role = MessageRole.assistant
        #expect(role == .assistant)
    }

    @Test("MessageRole has system case")
    func systemCase() {
        let role = MessageRole.system
        #expect(role == .system)
    }

    @Test("MessageRole all cases cover three values")
    func allCases() {
        let all: [MessageRole] = [.user, .assistant, .system]
        #expect(all.count == 3)
    }

    @Test("MessageRole can switch over cases")
    func switchCoverage() {
        func label(for role: MessageRole) -> String {
            switch role {
            case .user: return "user"
            case .assistant: return "assistant"
            case .system: return "system"
            }
        }
        #expect(label(for: .user) == "user")
        #expect(label(for: .assistant) == "assistant")
        #expect(label(for: .system) == "system")
    }
}

// MARK: - MessagePartContent Enum (MSG-02)

@MainActor
@Suite("MessagePartContent enum")
struct MessagePartContentTests {

    @Test("text case stores string")
    func textCase() {
        let part = MessagePartContent.text("Hello")
        if case .text(let value) = part {
            #expect(value == "Hello")
        } else {
            #expect(Bool(false), "Expected .text case")
        }
    }

    @Test("reasoning case stores string")
    func reasoningCase() {
        let part = MessagePartContent.reasoning("thinking")
        if case .reasoning(let value) = part {
            #expect(value == "thinking")
        } else {
            #expect(Bool(false), "Expected .reasoning case")
        }
    }

    @Test("toolCall case stores name, args, result, callID")
    func toolCallCase() {
        let part = MessagePartContent.toolCall(name: "read", args: "{}", result: "ok", callID: "call-1")
        if case .toolCall(let name, let args, let result, let callID) = part {
            #expect(name == "read")
            #expect(args == "{}")
            #expect(result == "ok")
            #expect(callID == "call-1")
        } else {
            #expect(Bool(false), "Expected .toolCall case")
        }
    }

    @Test("toolCall case stores nil result and callID")
    func toolCallNilResult() {
        let part = MessagePartContent.toolCall(name: "write", args: "{}", result: nil, callID: nil)
        if case .toolCall(_, _, let result, let callID) = part {
            #expect(result == nil)
            #expect(callID == nil)
        }
    }

    @Test("stepStart case")
    func stepStartCase() {
        let part = MessagePartContent.stepStart
        #expect(part.id == "step-start")
    }

    @Test("stepFinish case")
    func stepFinishCase() {
        let part = MessagePartContent.stepFinish
        #expect(part.id == "step-finish")
    }

    @Test("image case stores base64 and mimeType")
    func imageCase() {
        let part = MessagePartContent.image(base64: "abc123", mimeType: "image/png")
        if case .image(let b64, let mime) = part {
            #expect(b64 == "abc123")
            #expect(mime == "image/png")
        } else {
            #expect(Bool(false), "Expected .image case")
        }
    }

    // MARK: - ID computation

    @Test("text id uses text- prefix with hash")
    func textId() {
        let part = MessagePartContent.text("hello")
        #expect(part.id.hasPrefix("text-"))
    }

    @Test("reasoning id uses reasoning- prefix with hash")
    func reasoningId() {
        let part = MessagePartContent.reasoning("think")
        #expect(part.id.hasPrefix("reasoning-"))
    }

    @Test("toolCall id uses tool- prefix with callID when available")
    func toolCallIdWithCallID() {
        let part = MessagePartContent.toolCall(name: "read", args: "{}", result: nil, callID: "call-xyz")
        #expect(part.id == "tool-call-xyz")
    }

    @Test("toolCall id falls back to name-hash when callID is empty")
    func toolCallIdEmptyCallID() {
        let part = MessagePartContent.toolCall(name: "write", args: "{\"key\":\"val\"}", result: nil, callID: "")
        #expect(part.id.hasPrefix("tool-write-"))
    }

    @Test("toolCall id falls back to name-hash when callID is nil")
    func toolCallIdNilCallID() {
        let part = MessagePartContent.toolCall(name: "read", args: "{}", result: nil, callID: nil)
        #expect(part.id.hasPrefix("tool-read-"))
    }

    @Test("stepStart id is step-start")
    func stepStartId() {
        #expect(MessagePartContent.stepStart.id == "step-start")
    }

    @Test("stepFinish id is step-finish")
    func stepFinishId() {
        #expect(MessagePartContent.stepFinish.id == "step-finish")
    }

    @Test("image id uses image- prefix with hash")
    func imageId() {
        let part = MessagePartContent.image(base64: "base64data", mimeType: "image/png")
        #expect(part.id.hasPrefix("image-"))
    }
}

// MARK: - MessageResponseMergeLogic (MSG-02)

@MainActor
@Suite("MessageResponseMergeLogic comprehensive")
struct MessageResponseMergeLogicComprehensiveTests {

    // MARK: resolvedText

    @Test("resolvedText prefers serverText over existingContent and streamingText")
    func resolvedTextServerPriority() {
        let result = MessageResponseMergeLogic.resolvedText(
            serverText: "server",
            existingContent: "existing",
            streamingText: "streaming"
        )
        #expect(result == "server")
    }

    @Test("resolvedText uses existingContent when serverText is empty")
    func resolvedTextExistingFallback() {
        let result = MessageResponseMergeLogic.resolvedText(
            serverText: "",
            existingContent: "existing",
            streamingText: "streaming"
        )
        #expect(result == "existing")
    }

    @Test("resolvedText uses streamingText when both serverText and existingContent are empty")
    func resolvedTextStreamingFallback() {
        let result = MessageResponseMergeLogic.resolvedText(
            serverText: "",
            existingContent: "",
            streamingText: "streaming"
        )
        #expect(result == "streaming")
    }

    @Test("resolvedText returns empty when all inputs are empty")
    func resolvedTextAllEmpty() {
        let result = MessageResponseMergeLogic.resolvedText(
            serverText: "",
            existingContent: "",
            streamingText: ""
        )
        #expect(result.isEmpty)
    }

    // MARK: upsertTextPart

    @Test("upsertTextPart adds text part when parts is empty")
    func upsertTextAddsToEmpty() {
        var parts: [MessagePartContent] = []
        MessageResponseMergeLogic.upsertTextPart(&parts, text: "Hello")
        #expect(parts.count == 1)
        if case .text(let t) = parts[0] {
            #expect(t == "Hello")
        } else {
            #expect(Bool(false), "Expected .text")
        }
    }

    @Test("upsertTextPart replaces existing text part")
    func upsertTextReplaces() {
        var parts: [MessagePartContent] = [.text("old")]
        MessageResponseMergeLogic.upsertTextPart(&parts, text: "new")
        #expect(parts.count == 1)
        if case .text(let t) = parts[0] {
            #expect(t == "new")
        }
    }

    @Test("upsertTextPart appends after non-text parts")
    func upsertTextAppendsAfterReasoning() {
        var parts: [MessagePartContent] = [.reasoning("thinking")]
        MessageResponseMergeLogic.upsertTextPart(&parts, text: "answer")
        #expect(parts.count == 2)
        if case .text(let t) = parts[1] {
            #expect(t == "answer")
        }
    }

    @Test("upsertTextPart does nothing for empty text")
    func upsertTextEmpty() {
        var parts: [MessagePartContent] = [.text("existing")]
        MessageResponseMergeLogic.upsertTextPart(&parts, text: "")
        #expect(parts.count == 1)
    }

    // MARK: upsertReasoningPart

    @Test("upsertReasoningPart inserts reasoning at index 0 when parts empty")
    func upsertReasoningInsertsAtZero() {
        var parts: [MessagePartContent] = []
        MessageResponseMergeLogic.upsertReasoningPart(&parts, text: "thinking")
        #expect(parts.count == 1)
        if case .reasoning(let t) = parts[0] {
            #expect(t == "thinking")
        }
    }

    @Test("upsertReasoningPart inserts at index 0 when parts have other content")
    func upsertReasoningInsertsBeforeOtherParts() {
        var parts: [MessagePartContent] = [.text("answer")]
        MessageResponseMergeLogic.upsertReasoningPart(&parts, text: "thinking")
        #expect(parts.count == 2)
        if case .reasoning(let t) = parts[0] {
            #expect(t == "thinking")
        }
    }

    @Test("upsertReasoningPart replaces existing reasoning part")
    func upsertReasoningReplaces() {
        var parts: [MessagePartContent] = [.reasoning("old"), .text("answer")]
        MessageResponseMergeLogic.upsertReasoningPart(&parts, text: "new thinking")
        #expect(parts.count == 2)
        if case .reasoning(let t) = parts[0] {
            #expect(t == "new thinking")
        }
    }

    @Test("upsertReasoningPart does nothing for empty text")
    func upsertReasoningEmpty() {
        var parts: [MessagePartContent] = [.reasoning("existing")]
        MessageResponseMergeLogic.upsertReasoningPart(&parts, text: "")
        #expect(parts.count == 1)
    }

    // MARK: mergedAssistantMessage

    @Test("mergedAssistantMessage uses serverParts when provided")
    func mergedUsesServerParts() {
        let existing = Message(role: .assistant, content: "old")
        let serverParts: [MimoMessagePart] = [.text("new from server")]
        let result = MessageResponseMergeLogic.mergedAssistantMessage(
            existing: existing,
            serverParts: serverParts,
            serverText: "",
            streamingText: ""
        )
        #expect(result.content == "old")
        #expect(result.parts.count == 1)
        if case .text(let t) = result.parts[0] {
            #expect(t == "new from server")
        }
    }

    @Test("mergedAssistantMessage uses existing parts when no serverParts")
    func mergedUsesExistingParts() {
        let existing = Message(
            role: .assistant,
            content: "existing",
            parts: [.text("existing")],
            reasoning: "thinking"
        )
        let result = MessageResponseMergeLogic.mergedAssistantMessage(
            existing: existing,
            serverParts: nil,
            serverText: "",
            streamingText: ""
        )
        #expect(result.content == "existing")
        #expect(result.reasoning == "thinking")
    }

    @Test("mergedAssistantMessage upserts reasoning from existing.reasoning")
    func mergedIncludesReasoning() {
        let existing = Message(
            role: .assistant,
            content: "answer",
            parts: [],
            reasoning: "deep thought"
        )
        let result = MessageResponseMergeLogic.mergedAssistantMessage(
            existing: existing,
            serverParts: nil,
            serverText: "",
            streamingText: ""
        )
        #expect(result.reasoning == "deep thought")
        #expect(result.parts.contains { if case .reasoning = $0 { return true }; return false })
    }

    @Test("mergedAssistantMessage prefers serverText over existing content")
    func mergedPrefersServerText() {
        let existing = Message(role: .assistant, content: "existing")
        let result = MessageResponseMergeLogic.mergedAssistantMessage(
            existing: existing,
            serverParts: nil,
            serverText: "server text",
            streamingText: "streaming"
        )
        #expect(result.content == "server text")
    }

    @Test("mergedAssistantMessage merges serverParts with reasoning")
    func mergedServerPartsWithReasoning() {
        let serverParts: [MimoMessagePart] = [
            .reasoning("server thought"),
            .text("server answer")
        ]
        let existing = Message(role: .assistant, content: "old", reasoning: "old thought")
        let result = MessageResponseMergeLogic.mergedAssistantMessage(
            existing: existing,
            serverParts: serverParts,
            serverText: "",
            streamingText: ""
        )
        #expect(result.content == "old")
        #expect(result.reasoning == "server thought")
    }

    // MARK: deduplicatedParts

    @Test("deduplicatedParts removes adjacent duplicate text parts")
    func dedupAdjacentText() {
        let parts: [MessagePartContent] = [.text("hello"), .text("hello")]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 1)
    }

    @Test("deduplicatedParts removes non-adjacent duplicate text")
    func dedupNonAdjacentText() {
        let parts: [MessagePartContent] = [.text("hello"), .reasoning("think"), .text("hello")]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 2)
    }

    @Test("deduplicatedParts keeps adjacent duplicate reasoning")
    func dedupAdjacentReasoningKept() {
        let parts: [MessagePartContent] = [.reasoning("think"), .reasoning("think")]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 1)
    }

    @Test("deduplicatedParts keeps non-adjacent duplicate reasoning")
    func dedupNonAdjacentReasoningKept() {
        let parts: [MessagePartContent] = [.reasoning("think"), .text("hello"), .reasoning("think")]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 3)
    }

    @Test("deduplicatedParts passes through unique parts")
    func dedupUniqueParts() {
        let parts: [MessagePartContent] = [.text("a"), .text("b"), .reasoning("c")]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 3)
    }

    @Test("deduplicatedParts keeps non-text parts regardless of duplication")
    func dedupNonTextParts() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "read", args: "{}", result: "ok", callID: "1"),
            .toolCall(name: "read", args: "{}", result: "ok", callID: "1")
        ]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 2)
    }

    @Test("deduplicatedParts keeps stepStart and stepFinish")
    func dedupStepMarkers() {
        let parts: [MessagePartContent] = [.stepStart, .stepFinish, .stepStart, .stepFinish]
        let result = MessageResponseMergeLogic.deduplicatedParts(parts)
        #expect(result.count == 4)
    }

    // MARK: visibleText

    @Test("visibleText extracts text from parts")
    func visibleTextFromParts() {
        let message = Message(
            role: .assistant,
            content: "",
            parts: [.text("first"), .text("second")]
        )
        let result = MessageResponseMergeLogic.visibleText(message)
        #expect(result == "first\n\nsecond")
    }

    @Test("visibleText falls back to content when no text parts")
    func visibleTextFromContent() {
        let message = Message(
            role: .assistant,
            content: "fallback content",
            parts: [.reasoning("think")]
        )
        let result = MessageResponseMergeLogic.visibleText(message)
        #expect(result == "fallback content")
    }

    @Test("visibleText returns empty when no text and no content")
    func visibleTextEmpty() {
        let message = Message(
            role: .assistant,
            content: "",
            parts: [.reasoning("think")]
        )
        let result = MessageResponseMergeLogic.visibleText(message)
        #expect(result.isEmpty)
    }

    @Test("visibleText ignores empty text parts")
    func visibleTextIgnoresEmptyParts() {
        let message = Message(
            role: .assistant,
            content: "",
            parts: [.text(""), .text("actual")]
        )
        let result = MessageResponseMergeLogic.visibleText(message)
        #expect(result == "actual")
    }

    // MARK: reasoningForDisplay

    @Test("reasoningForDisplay returns empty when reasoning matches visible text")
    func reasoningHiddenWhenMatching() {
        let message = Message(
            role: .assistant,
            content: "hello world",
            parts: [.text("hello world")],
            reasoning: "hello world"
        )
        let result = MessageResponseMergeLogic.reasoningForDisplay(message)
        #expect(result.isEmpty)
    }

    @Test("reasoningForDisplay returns reasoning when it differs from visible text")
    func reasoningShownWhenDifferent() {
        let message = Message(
            role: .assistant,
            content: "short answer",
            parts: [.text("short answer")],
            reasoning: "long chain of thought"
        )
        let result = MessageResponseMergeLogic.reasoningForDisplay(message)
        #expect(result == "long chain of thought")
    }

    @Test("reasoningForDisplay returns empty when both reasoning and visible are empty")
    func reasoningEmptyWhenBothEmpty() {
        let message = Message(role: .assistant, content: "", reasoning: "")
        let result = MessageResponseMergeLogic.reasoningForDisplay(message)
        #expect(result.isEmpty)
    }

    @Test("reasoningForDisplay returns empty when reasoning is prefix of long visible text")
    func reasoningHiddenWhenPrefixOfLongText() {
        let longText = String(repeating: "word ", count: 30) // > 80 chars
        let message = Message(
            role: .assistant,
            content: longText,
            parts: [.text(longText)],
            reasoning: "word word word word word word word word word word word word word word word word word word word word word word word word word word word word word word "
        )
        let result = MessageResponseMergeLogic.reasoningForDisplay(message)
        #expect(result.isEmpty)
    }
}

// MARK: - Reasoning spoiler grouping
