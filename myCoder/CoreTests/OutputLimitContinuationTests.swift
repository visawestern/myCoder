import Testing
import Foundation
@testable import MyCoderCore

@Suite("Лимит вывода и авто-продолжение (книга, п. 1.1)")
struct OutputLimitContinuationTests {

    @Test("Продолжаем текст и незаконченный блок tool до заданного предела")
    func continueTextAndPartialTool() {
        #expect(StreamContinuationLogic.shouldContinue(finishReason: "length", response: "half of text", continuationCount: 0))
        #expect(StreamContinuationLogic.shouldContinue(finishReason: "length", response: #"```tool {"name":"write_file" "#, continuationCount: 0))
        #expect(!StreamContinuationLogic.shouldContinue(finishReason: "stop", response: "done", continuationCount: 0))
        #expect(!StreamContinuationLogic.shouldContinue(finishReason: "length", response: "half", continuationCount: 3, maxContinuations: 3))
        #expect(StreamContinuationLogic.shouldContinue(finishReason: "length", response: "more", continuationCount: 10))
        #expect(!StreamContinuationLogic.shouldContinue(finishReason: "length", response: "   ", continuationCount: 0))
    }

    @Test("Склейка убирает дубль на стыке и сохраняет остальное")
    func stitchDeduplicatesSeam() {
        #expect(StreamContinuationLogic.stitch(existing: "Hello wor", continuation: "world!") == "Hello world!")
        #expect(StreamContinuationLogic.stitch(existing: "abc", continuation: "def") == "abcdef")
        #expect(StreamContinuationLogic.stitch(existing: "", continuation: "x") == "x")
        let prefix = "```tool\n{\"name\":\"write_file\",\"args\":{\"content\":\"абв  "
        let tail = "  вгд\"}}\n```"
        #expect(StreamContinuationLogic.stitch(existing: prefix, continuation: tail) == prefix + tail)
        #expect(!StreamContinuationLogic.shouldContinue(
            finishReason: "length", response: prefix + tail, continuationCount: 1))
    }

    @Test("Сообщения продолжения добавляют часть ассистента и просьбу продолжить")
    func continuationMessagesShape() {
        let original = [DirectChatMessage(role: "user", content: "hi")]
        let next = StreamContinuationLogic.continuationMessages(original, assistantPartial: "par")
        #expect(next.count == 3)
        #expect(next[1] == DirectChatMessage(role: "assistant", content: "par"))
        #expect(next[2] == DirectChatMessage(role: "user", content: StreamContinuationLogic.continuationPrompt))
    }

    @Test("Два обрыва подряд показывают карточку, нормальный ответ сбрасывает счётчик")
    func warningAfterTwoCuts() {
        #expect(OutputLimitWarningLogic.nextCount(finishReason: "length", previous: 1) == 2)
        #expect(OutputLimitWarningLogic.nextCount(finishReason: "length", previous: 0, continuationsUsed: 3) == 4)
        #expect(OutputLimitWarningLogic.shouldShowCard(count: OutputLimitWarningLogic.nextCount(
            finishReason: "length", previous: 0, continuationsUsed: 1)))
        #expect(OutputLimitWarningLogic.nextCount(finishReason: "stop", previous: 2) == 0)
        #expect(!OutputLimitWarningLogic.shouldShowCard(count: 1))
        #expect(OutputLimitWarningLogic.cardMessage(limit: 1024).contains("1024"))
    }

    @Test("Лимит вывода читается из /models: max_output_tokens и top_provider")
    func parseModelsLimits() throws {
        let json = """
        {"data":[
          {"id":"a","max_output_tokens":4096},
          {"id":"b","top_provider":{"max_completion_tokens":8192}},
          {"id":"c","max_output_tokens":"2048"},
          {"id":"d"},
          {"name":"models/e","max_completion_tokens":1024}
        ]}
        """
        let limits = ModelOutputLimitLogic.outputLimits(fromModelsResponse: Data(json.utf8))
        #expect(limits["a"] == 4096)
        #expect(limits["b"] == 8192)
        #expect(limits["c"] == 2048)
        #expect(limits["d"] == nil)
        #expect(limits["e"] == 1024)
    }

    @Test("Битый ответ /models не падает и не выдумывает лимиты")
    func parseModelsInvalid() {
        #expect(ModelOutputLimitLogic.outputLimits(fromModelsResponse: Data("not json".utf8)).isEmpty)
        #expect(ModelOutputLimitLogic.outputLimits(fromModelsResponse: Data("{}".utf8)).isEmpty)
    }
}
