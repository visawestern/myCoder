import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Третий batch чистых static-функций: ChunkedSendSequencer стратегии/тексты.
@Suite("Чистые static-функции — batch 3")
struct PureStaticFunctionsBatch3Tests {

    private func chunk(_ i: Int, _ total: Int, _ text: String) -> PromptChunk {
        PromptChunk(index: i, total: total, text: text)
    }

    @Test("strategy: web/acp/serve → sequential, openAI/none → single")
    func strategy() {
        #expect(ChunkedSendSequencer.strategy(for: .web(configID: "w")) == .sequentialRequests)
        #expect(ChunkedSendSequencer.strategy(for: .acp) == .sequentialRequests)
        #expect(ChunkedSendSequencer.strategy(for: .mimoServe) == .sequentialRequests)
        #expect(ChunkedSendSequencer.strategy(for: .openAICompatible(baseURL: "x", apiKey: nil, model: "m")) == .singleRequest)
        #expect(ChunkedSendSequencer.strategy(for: .none) == .singleRequest)
    }

    @Test("payloads: пусто и один chunk")
    func payloadsEmptySingle() {
        #expect(ChunkedSendSequencer.payloads(for: [], strategy: .singleRequest).isEmpty)
        #expect(ChunkedSendSequencer.payloads(for: [chunk(1, 1, "only")], strategy: .singleRequest) == ["only"])
    }

    @Test("payloads: sequential маркирует первую/последнюю часть")
    func payloadsSequential() {
        let chunks = [chunk(1, 3, "A"), chunk(2, 3, "B"), chunk(3, 3, "C")]
        let payloads = ChunkedSendSequencer.payloads(for: chunks, strategy: .sequentialRequests)
        #expect(payloads.count == 3)
        #expect(payloads[0].contains("часть 1/3"))
        #expect(payloads[2].contains("последняя часть 3/3"))
        #expect(payloads[1] == "B")
    }

    @Test("combinedText: все части с разделителем")
    func combinedText() {
        let chunks = [chunk(1, 2, "A"), chunk(2, 2, "B")]
        let text = ChunkedSendSequencer.combinedText(for: chunks, strategy: .singleRequest)
        #expect(text.contains("A") && text.contains("B"))
        #expect(text.contains("\n\n"))
    }
}
