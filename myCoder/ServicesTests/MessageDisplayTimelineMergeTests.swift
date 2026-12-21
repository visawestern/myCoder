import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Assistant display timeline replacement")
struct MessageDisplayTimelineMergeTests {
    private let original = ContextAssemblyReport(
        entries: [.init(id: "fixture-context", key: "request", title: "Request", request: "q",
                        processing: "collect", result: "ready", status: .done, durationMilliseconds: 12)],
        summary: "Fixture scope", durationMilliseconds: 12
    )
    private let retry = "⚠︎ Retry 2 of 5"

    @Test("Context report and retry notice survive both live and final replacement")
    func liveThenFinal() throws {
        let previous: [MessagePartContent] = [
            .contextAssembly(original), .orchestratorNote(retry),
            .orchestratorNote("Not a retry notice"), .text("Superseded text"),
        ]
        let reasoning = MessagePartContent.reasoning("Planning")
        let tool = MessagePartContent.toolCall(name: "read_file", args: "{}", result: "ok", callID: "fixture")
        let live = MessageResponseMergeLogic.mergedDisplayParts(existing: previous, into: [reasoning, tool])
        #expect(live.map(\.id) == [.contextAssembly(original), reasoning, tool, .orchestratorNote(retry)].map(\.id))

        let answer = MessagePartContent.text("Completed answer")
        let final = MessageResponseMergeLogic.mergedDisplayParts(existing: live, into: [reasoning, tool, answer])
        #expect(final.map(\.id) == [.contextAssembly(original), reasoning, tool, .orchestratorNote(retry), answer].map(\.id))
        guard case .contextAssembly(let copied)? = final.first else {
            Issue.record("Expected the context report at the head of the final timeline")
            return
        }
        #expect(copied == original)
    }

    @Test("Replacement's own report wins and an existing retry notice is not duplicated")
    func replacementAlreadyOwnsMetadata() {
        let old: [MessagePartContent] = [.contextAssembly(original), .orchestratorNote(retry)]
        var updated = original
        updated.summary = "New context"
        let current: [MessagePartContent] = [.contextAssembly(updated), .orchestratorNote(retry), .text("New answer")]
        let merged = MessageResponseMergeLogic.mergedDisplayParts(existing: old, into: current)
        #expect(merged.map(\.id) == current.map(\.id))
        if case .contextAssembly(let actual)? = merged.first {
            #expect(actual == updated)
        } else {
            Issue.record("Expected the updated report")
        }
    }

    @Test("Without carry-forward metadata, the replacement timeline is untouched")
    func onlyCurrentTimeline() {
        let previous: [MessagePartContent] = [.text("old"), .orchestratorNote("old annotation")]
        let replacement: [MessagePartContent] = [.reasoning("new"), .text("new"), .text("last")]
        #expect(MessageResponseMergeLogic.mergedDisplayParts(existing: previous, into: replacement).map(\.id)
            == replacement.map(\.id))
    }
}
