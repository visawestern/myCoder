import Foundation
import Testing
import MyCoderCore
import MyCoderServices

/// The real navigator fallback uses raw resident messages. Its old canonical
/// display projection is the semantic oracle, including assistant folds and
/// filters that must not change any user identity, order or preview.
@Suite("Passive navigator user-only fallback")
struct PassiveNavigatorFallbackTests {
    private let time = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("User IDs, previews and ordinals survive actual thinking folds, shells and interrupted replies")
    func mixedFoldedHistory() throws {
        let longQuestion = String(repeating: "é", count: UserMessageNavigatorLogic.previewCharacterLimit + 25)
        let source: [Message] = [
            Message(id: "q-1", role: .user, content: "  First \n question  ", timestamp: time),
            Message(id: "thinking-1", role: .assistant, content: "", parts: [.reasoning("Start")],
                    reasoning: "Start", isFinished: true, timestamp: time),
            Message(id: "thinking-2", role: .assistant, content: "", parts: [.reasoning("Continue")],
                    reasoning: "Continue", isFinished: true, timestamp: time),
            Message(id: "answer", role: .assistant, content: "Result", parts: [.text("Result")],
                    isFinished: true, timestamp: time),
            Message(id: "blank-shell", role: .assistant, content: "", isFinished: true, timestamp: time),
            Message(id: "system", role: .system, content: "Synthetic note", timestamp: time),
            Message(id: "q-empty", role: .user, content: " \n ", timestamp: time),
            Message(id: "q-file", role: .user, content: "", files: [
                FileInfo(name: "fixture.md", type: .markdown, path: nil)
            ], timestamp: time),
            Message(id: "stream-shell", role: .assistant, content: "", isStreaming: true, timestamp: time),
            Message(id: "live", role: .assistant, content: "Partial response", isStreaming: true,
                    parts: [.text("Partial response")], timestamp: time),
            Message(id: "q-cafe\u{0301}", role: .user, content: longQuestion, timestamp: time),
            Message(id: "interrupted", role: .assistant, content: "Interrupted answer",
                    isFinished: false, wasInterrupted: true, timestamp: time),
            Message(id: "error", role: .assistant, content: "Synthetic error text", isFinished: true, timestamp: time)
        ]
        let displayed = MessageDisplayLogic.messagesForDisplay(source)
        // This is not a vacuous identity case: actual assistant folding and
        // removal happened. A user with blank preview remains a row.
        #expect(displayed.count < source.count)
        #expect(displayed.contains { $0.id == "q-empty" })
        let previous = UserMessageIndexLogic.entries(fromMessages: displayed)
        let candidate = UserMessageIndexLogic.entries(fromMessages: source)
        #expect(candidate == previous)
        #expect(candidate.map(\.id) == ["q-1", "q-file", "q-cafe\u{0301}"])
        #expect(candidate.map(\.ordinal) == [1, 2, 3])
        try #require(candidate.count == 3)
        #expect(candidate[0].preview == "First question")
        #expect(candidate[1].preview == "fixture.md")
        #expect(candidate[2].preview == String(longQuestion.prefix(UserMessageNavigatorLogic.previewCharacterLimit)) + "…")
        #expect(candidate.map { Array($0.id.utf8) } == previous.map { Array($0.id.utf8) })
    }

    @Test("Initial 60-row tail of a long response contains no user fallback entries even after actual folds")
    func longAssistantOnlyTail() throws {
        let chain = (0..<80).map { index in
            Message(id: "answer-\(index)", role: .assistant,
                    content: index.isMultiple(of: 2) ? "" : "Part \(index)",
                    parts: index.isMultiple(of: 2) ? [.reasoning("Reason \(index)")] : [.text("Part \(index)")],
                    reasoning: index.isMultiple(of: 2) ? "Reason \(index)" : "",
                    isFinished: true, timestamp: time.addingTimeInterval(Double(index)))
        }
        let history = [
            Message(id: "original-user", role: .user, content: "Long request", timestamp: time)
        ] + chain
        let initial = Array(history.suffix(60))
        #expect(initial.count == 60)
        #expect(initial.allSatisfy { $0.role == .assistant })
        let displayed = MessageDisplayLogic.messagesForDisplay(initial)
        #expect(displayed.count < initial.count)
        let previous = UserMessageIndexLogic.entries(fromMessages: displayed)
        let candidate = UserMessageIndexLogic.entries(fromMessages: initial)
        #expect(candidate == previous && candidate.isEmpty)
        // Once the genuine user anchor is resident, both routes restore the
        // exact same navigator entry, without making a DB/page/action call.
        let fullDisplay = MessageDisplayLogic.messagesForDisplay(history)
        let fullCandidate = UserMessageIndexLogic.entries(fromMessages: history)
        #expect(fullCandidate == UserMessageIndexLogic.entries(fromMessages: fullDisplay))
        #expect(fullCandidate.map(\.id) == ["original-user"])
    }

    @Test("Empty and user-only windows retain exact previous fallback")
    func emptyAndUserOnly() {
        let controls: [[Message]] = [
            [],
            [Message(id: "one", role: .user, content: "One", timestamp: time),
             Message(id: "two", role: .user, content: "Two", timestamp: time)]
        ]
        for raw in controls {
            let previous = UserMessageIndexLogic.entries(fromMessages: MessageDisplayLogic.messagesForDisplay(raw))
            let candidate = UserMessageIndexLogic.entries(fromMessages: raw)
            #expect(candidate == previous)
        }
    }
}
