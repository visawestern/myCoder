import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct SSE keeps separately reported usage within one connection")
struct DirectStreamUsageSnapshotsTests {
    @Test("Completion-only usage does not erase prompt tokens and identity before a terminal frame")
    func splitUsageSurvivesInterruption() {
        var stream = DirectChatStreamAccumulator()
        _ = stream.ingest(#"data: {"model":"fixture-m","choices":[{"delta":{"content":"Saved prefix"}}]}"#)
        _ = stream.ingest(#"data: {"choices":[],"usage":{"prompt_tokens":"128","cost_usd":0.125,"provider_id":"fixture-p"}}"#,
                          contextBytes: 99)
        let update = stream.ingest(#"data: {"choices":[],"usage":{"completion_tokens":7}}"#, contextBytes: 99)
        let usage = UsageCapture(promptTokens: 128, completionTokens: 7, costUSD: 0.125,
                                 modelID: "fixture-m", providerID: "fixture-p", contextBytes: 99)
        #expect(!stream.sawDone)
        #expect(update?.usage == usage)
        #expect(stream.result().usage == usage)
        #expect(stream.result().content == "Saved prefix")
    }

    @Test("Repeated snapshots do not add; explicit zero and complete counts replace earlier values")
    func cumulativeSnapshotsReplaceRatherThanAdd() {
        var stream = DirectChatStreamAccumulator()
        let first = #"data: {"usage":{"prompt_tokens":100,"completion_tokens":3}}"#
        let second = #"data: {"usage":{"prompt_tokens":0,"completion_tokens":"7"}}"#
        #expect(stream.ingest(first)?.usage?.totalTokens == 103)
        #expect(stream.ingest(first) == nil)
        #expect(stream.ingest(second)?.usage?.totalTokens == 7)
        #expect(stream.ingest(#"data: {"usage":{"completion_tokens":"invalid","cost":0.0}}"#)?.usage?.costUSD == 0)
        #expect(stream.result().usage?.promptTokens == 0)
        #expect(stream.result().usage?.completionTokens == 7)
        #expect(stream.ingest(#"data: {"usage":{"prompt_tokens":0,"completion_tokens":0}}"#) != nil)
        #expect(stream.result().usage == nil)
    }

    @Test("A changed model or provider cannot inherit the previous source's token report")
    func newIdentityDoesNotInheritPreviousUsage() {
        var stream = DirectChatStreamAccumulator()
        _ = stream.ingest(#"data: {"model":"before","usage":{"prompt_tokens":99,"provider_id":"before-p"}}"#)
        _ = stream.ingest(#"data: {"model":"after","choices":[{"delta":{"content":"Changed model"}}]}"#)
        #expect(stream.result().usage == nil)
        let newModel = stream.ingest(#"data: {"usage":{"completion_tokens":4,"provider_id":"before-p"}}"#)?.usage
        #expect(newModel?.modelID == "after")
        #expect(newModel?.totalTokens == 4)
        let newProvider = stream.ingest(#"data: {"model":"after","usage":{"prompt_tokens":8,"provider_id":"after-p"}}"#)?.usage
        #expect(newProvider?.providerID == "after-p")
        #expect(newProvider?.modelID == "after")
        #expect(newProvider?.totalTokens == 8)
    }
}
