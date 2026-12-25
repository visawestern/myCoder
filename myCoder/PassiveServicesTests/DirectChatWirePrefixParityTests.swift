import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Checks the ordinary direct request's locally encoded messages only.
/// No transport, provider-side cache, or mode-specific context assembly is exercised.
@Suite("Direct chat message wire prefix")
struct DirectChatWirePrefixParityTests {
    @Test("Appending an ordinary turn preserves prior UTF-8 message elements below the cap")
    func appendingTurnPreservesWireElements() throws {
        let system = "System 🧭\nKeep spacing."
        let nfc = "  \u{00E9}lan\t"
        let nfd = "  e\u{0301}lan\t"
        let repeated = "Repeated answer"
        let pending = "  Current question\r\n"
        let answer = "Новый ответ 🍃"
        let next = " Next question "
        let prior = [
            turn("user", nfc), turn("assistant", repeated),
            turn("user", nfd), turn("assistant", repeated),
            turn("user", "Third question"), turn("assistant", "Third answer"),
        ]

        let before = try wireMessages(system: system, prior: prior, user: pending)
        let after = try wireMessages(
            system: system, prior: prior + [turn("user", pending), turn("assistant", answer)], user: next
        )

        let beforeExpected = [("system", system)] + prior.map { ($0.role, $0.content) } + [("user", pending)]
        let afterExpected = beforeExpected + [("assistant", answer), ("user", next)]
        let beforeValues = try bytesAndRoles(before)
        let afterValues = try bytesAndRoles(after)
        #expect(beforeValues == bytesAndRoles(beforeExpected))
        #expect(afterValues == bytesAndRoles(afterExpected))
        let originalElements = try encodedElements(before)
        let extendedElements = try encodedElements(after)
        #expect(Array(extendedElements.prefix(originalElements.count)) == originalElements)
        #expect(Data(nfc.utf8) != Data(nfd.utf8))
    }

    @Test("The history cap and a changed system message do not promise prefix stability")
    func capAndSystemChangeBreakPrefix() throws {
        let prior = [
            turn("user", "old question"), turn("assistant", "old answer"),
            turn("user", "recent question"), turn("assistant", "recent answer"),
        ]
        let nextPrior = prior + [turn("user", "pending"), turn("assistant", "pending answer")]
        let original = try wireMessages(system: "system v1", prior: prior, user: "pending", maxTurns: 4)
        let capped = try wireMessages(system: "system v1", prior: nextPrior, user: "next", maxTurns: 4)
        let edited = try wireMessages(system: "system v2", prior: prior, user: "pending", maxTurns: 4)

        let cappedValues = try bytesAndRoles(capped)
        #expect(cappedValues == bytesAndRoles([
            ("system", "system v1"),
            ("user", "recent question"), ("assistant", "recent answer"),
            ("user", "pending"), ("assistant", "pending answer"), ("user", "next"),
        ]))
        let originalElements = try encodedElements(original)
        let cappedElements = try encodedElements(capped)
        let editedElements = try encodedElements(edited)
        #expect(cappedElements.first == originalElements.first)
        #expect(!cappedElements.starts(with: originalElements))
        #expect(editedElements.first != originalElements.first)
        #expect(Array(editedElements.dropFirst()) == Array(originalElements.dropFirst()))
    }

    private func turn(_ role: String, _ content: String) -> ChatHistoryBuilder.Turn {
        ChatHistoryBuilder.Turn(role: role, content: content, isFinished: true)
    }

    private func wireMessages(
        system: String, prior: [ChatHistoryBuilder.Turn], user: String, maxTurns: Int = 20
    ) throws -> [JSONValue] {
        let messages = ChatHistoryBuilder.messages(
            systemPrompt: system, priorTurns: prior, userText: user, maxTurns: maxTurns
        )
        let bytes = try DirectChatClient.requestBody(model: "fixture-model", messages: messages).encoded()
        let body = try JSONValue.decode(bytes)
        return try #require(body["messages"]?.arrayValue)
    }

    private struct WireText: Equatable {
        let role: String
        let utf8: Data
    }

    private func bytesAndRoles(_ entries: [JSONValue]) throws -> [WireText] {
        try entries.map { entry in
            let role = try #require(entry["role"]?.stringValue)
            let content = try #require(entry["content"]?.stringValue)
            return WireText(role: role, utf8: Data(content.utf8))
        }
    }

    private func bytesAndRoles(_ entries: [(String, String)]) -> [WireText] {
        entries.map { WireText(role: $0.0, utf8: Data($0.1.utf8)) }
    }

    private func encodedElements(_ entries: [JSONValue]) throws -> [Data] {
        try entries.map { try $0.encoded() }
    }
}
