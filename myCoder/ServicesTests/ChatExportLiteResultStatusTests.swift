import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Chat export distinguishes missing and empty lite tool results")
struct ChatExportLiteResultStatusTests {
    @Test(arguments: [ChatExportVariant.copyFullJSON, .saveJSON])
    func preservesCallState(_ variant: ChatExportVariant) throws {
        let snapshots = [
            message(id: "stopped", hasStoredResult: false, isStreaming: false),
            message(id: "running", hasStoredResult: false, isStreaming: true),
            message(id: "stored-empty", hasStoredResult: true, isStreaming: false),
            message(id: "visible-empty", hasStoredResult: false, isStreaming: false, result: "")
        ]
        let raw = try #require(ChatExportLogic.content(
            for: variant, messages: snapshots, title: "Synthetic export"
        ))
        let document = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let rows = try #require(document["messages"] as? [[String: Any]])
        #expect(rows.compactMap { $0["state"] as? String } == ["interrupted", "streaming", "finished", "finished"])
        let calls = rows.compactMap {
            ($0[variant == .copyFullJSON ? "parts" : "toolCalls"] as? [[String: Any]])?.first
        }
        #expect(calls.count == 4)
        #expect(calls.map { $0["state"] as? String } == ["interrupted", "running", nil, nil])
        #expect(calls.map { $0["result"] as? String } == [nil, nil, nil, ""])
    }

    /// - Input: unique fixture ID, lite result presence, turn activity and optional inline result.
    /// - Output: a detached assistant snapshot matching the lite history shape.
    /// - What: metadata is present for both NULL and empty stored results.
    /// - Dependencies: Message, ToolResultMeta.
    private func message(id: String, hasStoredResult: Bool, isStreaming: Bool, result: String? = nil) -> Message {
        Message(id: id, role: .assistant, content: "Fixture \(id)", isStreaming: isStreaming,
                parts: [.toolCall(name: "read_file", args: "{}", result: result, callID: id)],
                isFinished: !isStreaming, toolResultMeta: [
                    id: ToolResultMeta(callID: id, hasStoredResult: hasStoredResult, length: 0)
                ])
    }
}
