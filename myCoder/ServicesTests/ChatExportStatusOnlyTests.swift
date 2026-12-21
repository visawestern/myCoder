import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Status-only rows in chat JSON")
struct ChatExportStatusOnlyTests {
    private let exportedAt = Date(timeIntervalSince1970: 0)

    private func rows(_ variant: ChatExportVariant, _ messages: [Message]) throws -> [[String: Any]] {
        let raw = try #require(ChatExportLogic.content(
            for: variant, messages: messages, title: "Export fixture", exportedAt: exportedAt
        ))
        let document = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        return try #require(document["messages"] as? [[String: Any]])
    }

    @Test
    func pendingBeforeFirstTokenIsNotAnEmptyChat() throws {
        let active = Message(role: .assistant, content: "", isStreaming: true)
        for variant in [ChatExportVariant.copyFullJSON, .saveJSON] {
            let rows = try rows(variant, [active])
            #expect(rows.count == 1)
            #expect(rows.first?["state"] as? String == "streaming")
            #expect(rows.first?["partialToolCall"] == nil)
            #expect(rows.first?["hasIncompleteNativeToolCall"] == nil)
        }
    }

    @Test
    func hiddenStatusKeepsItsHistoryPositionWithoutDisclosingReasoning() throws {
        let finished = Message(role: .assistant, content: "First answer", isFinished: true)
        let thinking = Message(role: .assistant, content: "", isStreaming: true, reasoning: "NOT-IN-COMPACT")
        let latest = Message(role: .user, content: "Second request", isFinished: true)
        let rows = try rows(.saveJSON, [finished, thinking, latest])
        #expect(rows.compactMap { $0["state"] as? String } == ["finished", "streaming", "finished"])
        #expect(rows.compactMap { $0["text"] as? String } == ["First answer", "", "Second request"])
        #expect(!rows.contains { $0["reasoning"] != nil || $0["hasIncompleteNativeToolCall"] != nil })
    }

    @Test
    func hiddenStoppedTurnSurvivesButFinishedShellDoesNot() throws {
        let stopped = Message(role: .assistant, content: "", isFinished: true, wasInterrupted: true)
        let finishedShell = Message(role: .assistant, content: "", isFinished: true)
        let saved = try rows(.saveJSON, [finishedShell, stopped])
        #expect(saved.count == 1)
        #expect(saved.first?["state"] as? String == "interrupted")
        #expect(saved.first?["toolCalls"] == nil)
        #expect(ChatExportLogic.content(for: .saveJSON, messages: [finishedShell], title: "Fixture") == nil)
        #expect(ChatExportLogic.content(for: .saveMarkdown, messages: [stopped], title: "Fixture") == nil)
    }
}
