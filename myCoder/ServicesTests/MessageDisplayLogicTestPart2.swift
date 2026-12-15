import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Reasoning spoiler grouping")
struct ReasoningSpoilerGroupingTests {

    @Test("Reasoning from every assistant message in one turn lands in one spoiler")
    func combinesReasoningAcrossToolRounds() {
        let messages = [
            Message(role: .user, content: "go"),
            Message(
                role: .assistant,
                content: "",
                parts: [.reasoning("first"), .toolCall(name: "read", args: "{}", result: nil, callID: "1")],
                reasoning: "first"
            ),
            Message(
                role: .assistant,
                content: "",
                parts: [.reasoning("second"), .toolCall(name: "read", args: "{}", result: nil, callID: "2")],
                reasoning: "second"
            ),
            Message(
                role: .assistant,
                content: "answer",
                parts: [.reasoning("third"), .text("answer")],
                reasoning: "third"
            )
        ]

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        #expect(displayed.count == 4)
        #expect(displayed[1].reasoning == "first\n\nsecond\n\nthird")
        #expect(displayed[2].reasoning.isEmpty)
        #expect(displayed[3].reasoning.isEmpty)
        #expect(displayed[1].parts.contains { part in
            if case .reasoning("first\n\nsecond\n\nthird") = part { return true }
            return false
        })
    }

    @Test("Reasoning stays separated when a user message starts a new turn")
    func keepsTurnsSeparate() {
        let messages = [
            Message(role: .user, content: "one"),
            Message(role: .assistant, content: "answer one", parts: [.text("answer one")], reasoning: "a"),
            Message(role: .user, content: "two"),
            Message(role: .assistant, content: "answer two", parts: [.text("answer two")], reasoning: "b")
        ]

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        #expect(displayed.count == 4)
        #expect(displayed[1].reasoning == "a")
        #expect(displayed[3].reasoning == "b")
    }

    @Test("A thinking-only preamble and later tool rounds share one spoiler")
    func foldsPreambleWithToolRounds() {
        let messages = [
            Message(role: .user, content: "go"),
            Message(role: .assistant, content: "", parts: [.reasoning("preamble")], reasoning: "preamble"),
            Message(
                role: .assistant,
                content: "",
                parts: [.reasoning("tool thought"), .toolCall(name: "read", args: "{}", result: nil, callID: "1")],
                reasoning: "tool thought"
            ),
            Message(
                role: .assistant,
                content: "answer",
                parts: [.reasoning("final thought"), .text("answer")],
                reasoning: "final thought"
            )
        ]

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        #expect(displayed.count == 4)
        #expect(displayed[1].reasoning == "preamble\n\ntool thought\n\nfinal thought")
        #expect(displayed[2].reasoning.isEmpty)
        #expect(displayed[3].reasoning.isEmpty)
    }

    @Test("Live reasoning stays with the streaming bubble")
    func keepsLiveReasoningInPlace() {
        let messages = [
            Message(role: .user, content: "go"),
            Message(
                role: .assistant,
                content: "",
                parts: [.reasoning("finished"), .toolCall(name: "read", args: "{}", result: nil, callID: "1")],
                reasoning: "finished"
            ),
            Message(
                role: .assistant,
                content: "",
                isStreaming: true,
                parts: [.reasoning("live")],
                reasoning: "live"
            )
        ]

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        #expect(displayed[1].reasoning == "finished")
        #expect(displayed[2].reasoning == "live")
    }

    @Test("Duplicate reasoning across the channel and a part is kept once")
    func deduplicatesRepeatedChunks() {
        let messages = [
            Message(role: .user, content: "go"),
            Message(
                role: .assistant,
                content: "",
                parts: [.reasoning("same"), .toolCall(name: "read", args: "{}", result: nil, callID: "1")],
                reasoning: "same"
            ),
            Message(
                role: .assistant,
                content: "answer",
                parts: [.reasoning("next"), .text("answer")],
                reasoning: "next"
            )
        ]

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        #expect(displayed[1].reasoning == "same\n\nnext")
    }
}

// MARK: - Stop Generation Notification Wiring (MSG-03)

@MainActor
@Suite("Stop Generation Notification Wiring")
struct StopGenerationNotificationWiringTests {

    @Test("stopGeneration notification name has correct raw value")
    func notificationNameRawValue() {
        #expect(Notification.Name.stopGeneration.rawValue == "MiMoStopGeneration")
    }

    @Test("stopGeneration notification can be posted and received")
    func notificationIsPostedAndReceived() {
        var received = false
        let observer = NotificationCenter.default.addObserver(
            forName: .stopGeneration,
            object: nil,
            queue: nil
        ) { _ in
            received = true
        }

        NotificationCenter.default.post(name: .stopGeneration, object: nil)

        #expect(received)
        NotificationCenter.default.removeObserver(observer)
    }
}

// MARK: - Message Retry Logic (MSG-06)

@MainActor
@Suite("Message Retry Logic")
struct MessageRetryLogicTests {

    static func findPrecedingUserMessage(
        in messages: [Message],
        for assistantID: String
    ) -> Message? {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return nil }
        for i in (0..<index).reversed() {
            if messages[i].role == .user {
                return messages[i]
            }
        }
        return nil
    }

    @Test("finds preceding user message for assistant message")
    func findsPrecedingUser() {
        let userMsg = Message(id: "u1", role: .user, content: "Hello")
        let assistantMsg = Message(id: "a1", role: .assistant, content: "Hi there")
        let messages = [userMsg, assistantMsg]

        let found = MessageRetryLogicTests.findPrecedingUserMessage(in: messages, for: "a1")
        #expect(found?.id == "u1")
    }

    @Test("returns nil when no preceding user message exists")
    func noPrecedingUser() {
        let msg = Message(id: "a1", role: .assistant, content: "Hi")
        let messages = [msg]

        let found = MessageRetryLogicTests.findPrecedingUserMessage(in: messages, for: "a1")
        #expect(found == nil)
    }

    @Test("returns nil when assistant message ID is not in the list")
    func unknownAssistantID() {
        let msg = Message(id: "u1", role: .user, content: "Hello")
        let messages = [msg]

        let found = MessageRetryLogicTests.findPrecedingUserMessage(in: messages, for: "nonexistent")
        #expect(found == nil)
    }

    @Test("skips assistant messages between user and target")
    func skipsIntermediateAssistantMessages() {
        let userMsg = Message(id: "u1", role: .user, content: "Hello")
        let otherAssistant = Message(id: "a0", role: .assistant, content: "Old")
        let targetAssistant = Message(id: "a1", role: .assistant, content: "New")
        let messages = [userMsg, otherAssistant, targetAssistant]

        let found = MessageRetryLogicTests.findPrecedingUserMessage(in: messages, for: "a1")
        #expect(found?.id == "u1")
    }

    @Test("returns the nearest preceding user message")
    func nearestPrecedingUser() {
        let user1 = Message(id: "u1", role: .user, content: "First")
        let assistant1 = Message(id: "a1", role: .assistant, content: "Response 1")
        let user2 = Message(id: "u2", role: .user, content: "Second")
        let assistant2 = Message(id: "a2", role: .assistant, content: "Response 2")
        let messages = [user1, assistant1, user2, assistant2]

        let found = MessageRetryLogicTests.findPrecedingUserMessage(in: messages, for: "a2")
        #expect(found?.id == "u2")
    }
}

// MARK: - ToolCallPresentationLogic (MSG-11)

@MainActor
@Suite("ToolCallPresentationLogic")
struct ToolCallPresentationLogicAdditionalTests {

    // MARK: argumentSections

    @Test("argumentSections handles non-JSON string as single value section")
    func argsNonJSON() {
        let sections = ToolCallPresentationLogic.argumentSections(from: "plain text")
        #expect(sections.count == 1)
        #expect(sections[0].key == "value")
        #expect(sections[0].value == "plain text")
    }

    @Test("argumentSections parses JSON dictionary into sections sorted by priority")
    func argsJSONDict() {
        let args = #"{"command":"ls -la","path":"/tmp","verbose":true}"#
        let sections = ToolCallPresentationLogic.argumentSections(from: args)
        // path has priority 0, command priority 1, verbose priority 2
        #expect(sections[0].key == "path")
        #expect(sections[1].key == "command")
        #expect(sections[2].key == "verbose")
    }

    @Test("argumentSections returns empty for empty JSON object")
    func argsEmptyObject() {
        let sections = ToolCallPresentationLogic.argumentSections(from: "{}")
        #expect(sections.isEmpty)
    }

    // MARK: title

    @Test("title for write tool with path shows Writing filename")
    func titleWriteTool() {
        let title = ToolCallPresentationLogic.title(
            name: "write",
            args: #"{"path":"/project/src/main.swift"}"#
        )
        #expect(title == "Writing main.swift")
    }

    @Test("title for edit tool with path shows Editing filename")
    func titleEditTool() {
        let title = ToolCallPresentationLogic.title(
            name: "edit",
            args: #"{"file":"/project/src/main.swift"}"#
        )
        #expect(title == "Editing main.swift")
    }

    @Test("title for read tool with path shows Reading filename")
    func titleReadTool() {
        let title = ToolCallPresentationLogic.title(
            name: "read",
            args: #"{"filepath":"/project/README.md"}"#
        )
        #expect(title == "Reading README.md")
    }

    @Test("title for search tool with query shows Searching for query")
    func titleSearchTool() {
        let title = ToolCallPresentationLogic.title(
            name: "search",
            args: #"{"query":"TODO"}"#
        )
        #expect(title == "Searching for TODO")
    }

    @Test("title for grep tool with pattern shows Searching for pattern")
    func titleGrepTool() {
        let title = ToolCallPresentationLogic.title(
            name: "grep",
            args: #"{"pattern":"FIXME"}"#
        )
        #expect(title == "Searching for FIXME")
    }

    @Test("title for bash tool with command shows Running command")
    func titleBashTool() {
        let title = ToolCallPresentationLogic.title(
            name: "bash",
            args: #"{"command":"make build"}"#
        )
        #expect(title == "Running make build")
    }

    @Test("title for fetch tool with url shows Fetching url")
    func titleFetchTool() {
        let title = ToolCallPresentationLogic.title(
            name: "fetch",
            args: #"{"url":"https://example.com"}"#
        )
        #expect(title == "Fetching https://example.com")
    }

    @Test("title for unknown tool falls back to capitalized name")
    func titleUnknownTool() {
        let title = ToolCallPresentationLogic.title(
            name: "unknown_tool",
            args: "{}"
        )
        #expect(title == "Unknown Tool")
    }

    @Test("title uses description when available for unknown tool")
    func titleWithDescription() {
        let title = ToolCallPresentationLogic.title(
            name: "custom",
            args: #"{"description":"Running custom logic"}"#
        )
        #expect(title == "Running custom logic")
    }

    @Test("title for task tool uses description")
    func titleTaskTool() {
        let title = ToolCallPresentationLogic.title(
            name: "task",
            args: #"{"title":"Implement login feature"}"#
        )
        #expect(title == "Implement login feature")
    }

    @Test("title for sleep tool includes duration")
    func titleSleepTool() {
        let title = ToolCallPresentationLogic.title(
            name: "sleep",
            args: #"{"duration":"5"}"#
        )
        #expect(title == "⏳ Waiting 5s")
    }

    // MARK: formattedResult

    @Test("formattedResult pretty-prints valid JSON")
    func formattedResultValidJSON() {
        let result = ToolCallPresentationLogic.formattedResult(#"{"key":"value","num":42}"#)
        #expect(result.contains("\"key\" : \"value\""))
        #expect(result.contains("\"num\" : 42"))
    }

    @Test("formattedResult returns raw string for non-JSON")
    func formattedResultNonJSON() {
        let result = ToolCallPresentationLogic.formattedResult("plain output")
        #expect(result == "plain output")
    }

    @Test("formattedResult handles empty string")
    func formattedResultEmpty() {
        let result = ToolCallPresentationLogic.formattedResult("")
        #expect(result.isEmpty)
    }
}

// MARK: - MessageDisplayLogic Image Handling (MSG-12)

@MainActor
@Suite("MessageDisplayLogic Image Handling")
struct MessageDisplayLogicImageTests {

    @Test("attachedImagesForDisplay returns images when message has no image parts")
    func attachedImagesDisplayedWhenNoParts() {
        let image = ClipboardImage(base64: "deadbeef", mimeType: "image/png")
        let message = Message(role: .user, content: "check this", attachedImages: [image])
        #expect(!MessageDisplayLogic.hasImageParts(message))
        #expect(MessageDisplayLogic.attachedImagesForDisplay(message).count == 1)
    }

    @Test("attachedImagesForDisplay returns empty when message has image parts")
    func attachedImagesHiddenWhenPartsExist() {
        let image = ClipboardImage(base64: "abc123", mimeType: "image/png")
        let message = Message(
            role: .user,
            content: "check this",
            parts: [.image(base64: "abc123", mimeType: "image/png")],
            attachedImages: [image]
        )
        #expect(MessageDisplayLogic.hasImageParts(message))
        #expect(MessageDisplayLogic.attachedImagesForDisplay(message).isEmpty)
    }

    @Test("attachedImagesForDisplay returns empty when attachedImages is nil")
    func attachedImagesNil() {
        let message = Message(role: .user, content: "no images")
        #expect(!MessageDisplayLogic.hasImageParts(message))
        #expect(MessageDisplayLogic.attachedImagesForDisplay(message).isEmpty)
    }

    @Test("attachedImagesForDisplay returns empty when message has both image parts and attachedImages")
    func attachedImagesEmptyWithImageParts() {
        let message = Message(
            role: .user,
            content: "",
            parts: [.image(base64: "xyz", mimeType: "image/png"), .text("desc")],
            attachedImages: [ClipboardImage(base64: "xyz", mimeType: "image/png")]
        )
        #expect(MessageDisplayLogic.attachedImagesForDisplay(message).isEmpty)
    }

    @Test("hasImageParts returns true when parts contain image")
    func hasImagePartsTrue() {
        let message = Message(
            role: .user,
            content: "",
            parts: [.image(base64: "data", mimeType: "image/jpeg")]
        )
        #expect(MessageDisplayLogic.hasImageParts(message))
    }

    @Test("hasImageParts returns false when parts contain no image")
    func hasImagePartsFalse() {
        let message = Message(
            role: .user,
            content: "",
            parts: [.text("hello")]
        )
        #expect(!MessageDisplayLogic.hasImageParts(message))
    }

    @Test("hasImageParts returns false when message has no parts")
    func hasImagePartsEmpty() {
        let message = Message(role: .user, content: "hello")
        #expect(!MessageDisplayLogic.hasImageParts(message))
    }
}

// MARK: - Markdown Text Scale & Parsing (MSG-13)
