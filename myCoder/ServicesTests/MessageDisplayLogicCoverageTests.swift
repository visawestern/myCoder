import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Прямое покрытие правил отображения сообщений: консолидация reasoning по
/// ходу, складывание thinking-строк, склейка подряд идущих thinking-сообщений,
/// фильтрация пустых оболочек и группировка частей по шагам.
///
/// Входы: сообщения и части в памяти (без БД/UI).
/// Выходы: проверенные тексты/части/флаги и границы сегментов.
/// Зависимости: только модель `Message`; production-код не меняется.
@Suite("MessageDisplayLogic — полное покрытие правил")
struct MessageDisplayLogicCoverageTests {

    // MARK: - Helpers

    private func texts(_ parts: [MessagePartContent]) -> [String] {
        parts.compactMap { part in
            if case .text(let text) = part { return text }
            return nil
        }
    }

    private func reasoningTexts(_ parts: [MessagePartContent]) -> [String] {
        parts.compactMap { part in
            if case .reasoning(let text) = part { return text }
            return nil
        }
    }

    private func hasStepMarker(_ parts: [MessagePartContent]) -> Bool {
        parts.contains { MessageDisplayLogic.isExecutionStepMarker($0) }
    }

    private func assistant(_ id: String = "a", content: String = "",
                           parts: [MessagePartContent] = [],
                           reasoning: String = "",
                           isStreaming: Bool = false,
                           tokensAdded: Int? = nil,
                           tokensRemoved: Int? = nil,
                           attachedImages: [ClipboardImage]? = nil,
                           startedAt: Date? = nil,
                           endedAt: Date? = nil) -> Message {
        Message(id: id, role: .assistant, content: content, isStreaming: isStreaming,
                tokensAdded: tokensAdded, tokensRemoved: tokensRemoved, parts: parts,
                reasoning: reasoning, reasoningStartedAt: startedAt,
                reasoningEndedAt: endedAt, attachedImages: attachedImages)
    }

    private let start = Date(timeIntervalSince1970: 1_000)
    private let end = Date(timeIntervalSince1970: 2_000)

    // MARK: - messagesForDisplay

    @Test("messagesForDisplay: thinking складывается в ответ, пустая оболочка скрыта")
    func messagesForDisplayPipeline() {
        let user = Message(role: .user, content: "q")
        let thinking = assistant("t", reasoning: "think", isStreaming: false)
        let answer = assistant("r", content: "answer", parts: [.text("answer")])
        let shell = assistant("shell")

        let result = MessageDisplayLogic.messagesForDisplay([user, thinking, answer, shell])

        #expect(result.count == 2)
        #expect(result[0].role == .user)
        #expect(result[1].id == "r")
        #expect(result[1].reasoning == "think")
        #expect(result[1].content == "answer")
    }

    // MARK: - consolidateReasoningByTurn

    @Test("consolidateReasoningByTurn: reasoning всех ответов хода у первого")
    func consolidateAcrossTurn() {
        let user = Message(role: .user, content: "q")
        let first = assistant("a1", content: "one", parts: [.text("one")],
                              reasoning: "r1", startedAt: start)
        let second = assistant("a2", content: "two",
                               parts: [.text("two"), .reasoning("r2")],
                               reasoning: "r2", endedAt: end)

        let result = MessageDisplayLogic.consolidateReasoningByTurn([user, first, second])

        #expect(result[1].reasoning == "r1\n\nr2")
        #expect(reasoningTexts(result[1].parts) == ["r1\n\nr2"])
        #expect(result[1].reasoningStartedAt == start)
        #expect(result[1].reasoningEndedAt == end)
        #expect(result[2].reasoning.isEmpty)
        #expect(reasoningTexts(result[2].parts).isEmpty)
        #expect(texts(result[2].parts) == ["two"])
    }

    @Test("consolidateReasoningByTurn: streaming-ответ блокирует перенос")
    func consolidateSkipsStreamingTurn() {
        let user = Message(role: .user, content: "q")
        let first = assistant("a1", reasoning: "r1")
        let second = assistant("a2", reasoning: "r2", isStreaming: true)

        let result = MessageDisplayLogic.consolidateReasoningByTurn([user, first, second])

        #expect(result[1].reasoning == "r1")
        #expect(result[2].reasoning == "r2")
    }

    @Test("consolidateReasoningByTurn: один ответ, пустой ход и хвост без user")
    func consolidateGuards() {
        // Один assistant — guard count > 1.
        let single = [Message(role: .user, content: "q"),
                      assistant("a", reasoning: "r")]
        #expect(MessageDisplayLogic.consolidateReasoningByTurn(single)[1].reasoning == "r")

        // Два assistant без reasoning — guard chunks.isEmpty.
        let empty = [Message(role: .user, content: "q"),
                     assistant("a1", content: "1"), assistant("a2", content: "2")]
        #expect(MessageDisplayLogic.consolidateReasoningByTurn(empty).count == 3)

        // Ход без открывающего user — turnStart nil.
        let noUser = [assistant("a1", reasoning: "r1"),
                      assistant("a2", reasoning: "r2")]
        let noUserResult = MessageDisplayLogic.consolidateReasoningByTurn(noUser)
        #expect(noUserResult[0].reasoning == "r1")
        #expect(noUserResult[1].reasoning == "r2")

        // Хвостовой ход после user обрабатывается финальным flushTurn.
        let trailing = [Message(role: .user, content: "q"),
                        assistant("a1", reasoning: "r1"),
                        assistant("a2", reasoning: "r2")]
        #expect(MessageDisplayLogic.consolidateReasoningByTurn(trailing)[1].reasoning
                == "r1\n\nr2")
    }

    @Test("consolidateReasoningByTurn: поле и часть с тем же текстом не дублируются")
    func consolidateDeduplicates() {
        let user = Message(role: .user, content: "q")
        let first = assistant("a1", parts: [.reasoning("same")], reasoning: "same")
        let second = assistant("a2", content: "x", parts: [.text("x")])

        let result = MessageDisplayLogic.consolidateReasoningByTurn([user, first, second])

        #expect(result[1].reasoning == "same")
        #expect(reasoningTexts(result[1].parts) == ["same"])
    }

    // MARK: - deduplicatedReasoning

    @Test("deduplicatedReasoning: поле + части, trim и пустые пропуски")
    func deduplicatedReasoningCases() {
        let message = assistant("a", parts: [
            .reasoning("  first  "), .reasoning("first"), .reasoning("   "),
            .reasoning("second")
        ], reasoning: "first")
        #expect(MessageDisplayLogic.deduplicatedReasoning(message) == "first\n\nsecond")

        #expect(MessageDisplayLogic.deduplicatedReasoning(assistant("e")).isEmpty)
    }

    // MARK: - foldThinkingIntoFollowingReply

    @Test("fold: thinking с шагами переносится в следующий ответ")
    func foldWithStepMarkers() {
        let thinking = assistant("t", parts: [.stepStart, .reasoning("think"), .stepFinish],
                                 reasoning: "think")
        let reply = assistant("r", content: "answer",
                              parts: [.reasoning("stale"), .text("answer")])

        let result = MessageDisplayLogic.foldThinkingIntoFollowingReply([thinking, reply])

        #expect(result.count == 1)
        #expect(result[0].id == "r")
        #expect(result[0].reasoning == "think\n\nstale")
        #expect(reasoningTexts(result[0].parts) == ["think\n\nstale"])
        #expect(texts(result[0].parts) == ["answer"])
        #expect(hasStepMarker(result[0].parts))
    }

    @Test("fold: только шаги без reasoning — маркеры переносятся, текст остаётся")
    func foldStepOnlyThinking() {
        let thinking = assistant("t", parts: [.stepStart, .stepFinish])
        let reply = assistant("r", content: "answer", parts: [.text("answer")])

        let result = MessageDisplayLogic.foldThinkingIntoFollowingReply([thinking, reply])

        #expect(result.count == 1)
        #expect(result[0].reasoning.isEmpty)
        #expect(reasoningTexts(result[0].parts).isEmpty)
        #expect(texts(result[0].parts) == ["answer"])
        #expect(result[0].parts.count == 3)
    }

    @Test("fold: без видимого ответа не складывает; шаги без reasoning удаляются")
    func foldGuards() {
        // Следующий assistant без видимого текста — не складываем.
        let thinking = assistant("t", reasoning: "think")
        let blank = assistant("b", reasoning: "other")
        let kept = MessageDisplayLogic.foldThinkingIntoFollowingReply([thinking, blank])
        #expect(kept.count == 2)

        // Thinking-only без reasoning и не streaming — удаляется.
        let stepOnly = assistant("s", parts: [.stepStart])
        let dropped = MessageDisplayLogic.foldThinkingIntoFollowingReply([stepOnly])
        #expect(dropped.isEmpty)

        // Streaming thinking-only сохраняется.
        let streaming = assistant("st", isStreaming: true)
        let streamed = MessageDisplayLogic.foldThinkingIntoFollowingReply([streaming])
        #expect(streamed.count == 1)

        // Thinking в конце без пары сохраняется.
        let trailing = MessageDisplayLogic.foldThinkingIntoFollowingReply([thinking])
        #expect(trailing.count == 1)
    }

    // MARK: - isThinkingOnly / shouldDisplay

    @Test("isThinkingOnly: все охранные условия")
    func isThinkingOnlyGuards() {
        #expect(!MessageDisplayLogic.isThinkingOnly(Message(role: .user, content: "q")))
        #expect(!MessageDisplayLogic.isThinkingOnly(assistant("a", content: "text")))
        #expect(!MessageDisplayLogic.isThinkingOnly(
            assistant("a", parts: [.text("part")])))
        #expect(!MessageDisplayLogic.isThinkingOnly(
            assistant("a", parts: [.toolCall(name: "run", args: "{}", result: nil, callID: "1")])))
        #expect(!MessageDisplayLogic.isThinkingOnly(
            assistant("a", attachedImages: [ClipboardImage(base64: "x", mimeType: "image/png")])))
        #expect(!MessageDisplayLogic.isThinkingOnly(
            assistant("a", parts: [.image(base64: "x", mimeType: "image/png")])))
        #expect(!MessageDisplayLogic.isThinkingOnly(assistant("a", tokensAdded: 1)))
        #expect(!MessageDisplayLogic.isThinkingOnly(assistant("a", tokensRemoved: 2)))

        // Пустой массив вложений не блокирует.
        #expect(MessageDisplayLogic.isThinkingOnly(assistant("a", reasoning: "r",
                                                             attachedImages: [])))
        #expect(MessageDisplayLogic.isThinkingOnly(assistant("a", reasoning: "r")))
        #expect(MessageDisplayLogic.isThinkingOnly(assistant("a", parts: [.stepStart])))
        #expect(MessageDisplayLogic.isThinkingOnly(assistant("a", parts: [.stepFinish])))
        #expect(!MessageDisplayLogic.isThinkingOnly(
            assistant("a", parts: [.routeInfo(chips: ["x"])])))
        #expect(MessageDisplayLogic.isThinkingOnly(assistant("a", isStreaming: true)))
        #expect(!MessageDisplayLogic.isThinkingOnly(assistant("a")))
    }

    @Test("shouldDisplay: не-assistant, thinking-only и пустая оболочка")
    func shouldDisplayCases() {
        #expect(MessageDisplayLogic.shouldDisplay(Message(role: .user, content: "q")))
        #expect(MessageDisplayLogic.shouldDisplay(assistant("a", reasoning: "r")))
        #expect(MessageDisplayLogic.shouldDisplay(assistant("a", parts: [.stepStart])))
        #expect(MessageDisplayLogic.shouldDisplay(assistant("a", parts: [.stepFinish])))
        #expect(MessageDisplayLogic.shouldDisplay(assistant("a", isStreaming: true)))
        #expect(!MessageDisplayLogic.shouldDisplay(assistant("a")))
        #expect(MessageDisplayLogic.shouldDisplay(assistant("a", content: "text")))
    }

    // MARK: - groupPartsByExecutionSteps

    @Test("groupPartsByExecutionSteps: преамбула, завершённый шаг и активный шаг")
    func groupSteps() {
        let parts: [MessagePartContent] = [
            .text("pre"), .stepStart, .text("one"), .reasoning("skip"),
            .stepFinish, .stepStart, .text("two")
        ]
        let segments = MessageDisplayLogic.groupPartsByExecutionSteps(parts)

        #expect(segments.count == 3)
        #expect(segments[0].id == "preamble-0")
        #expect(segments[0].stepNumber == 0)
        #expect(segments[0].isComplete && !segments[0].isActive)
        #expect(texts(segments[0].parts) == ["pre"])

        #expect(segments[1].id == "step-1-1")
        #expect(segments[1].stepNumber == 1)
        #expect(segments[1].isComplete && !segments[1].isActive)
        #expect(texts(segments[1].parts) == ["one"])

        #expect(segments[2].id == "step-2-active")
        #expect(segments[2].stepNumber == 2)
        #expect(!segments[2].isComplete && segments[2].isActive)
        #expect(texts(segments[2].parts) == ["two"])
    }

    @Test("groupPartsByExecutionSteps: пустой ввод, пустой шаг и хвост вне шага")
    func groupStepEdges() {
        #expect(MessageDisplayLogic.groupPartsByExecutionSteps([]).isEmpty)

        let emptyStep = MessageDisplayLogic.groupPartsByExecutionSteps([.stepFinish])
        #expect(emptyStep.count == 1)
        #expect(emptyStep[0].stepNumber == 0)
        #expect(emptyStep[0].parts.isEmpty)

        let tail = MessageDisplayLogic.groupPartsByExecutionSteps(
            [.stepStart, .text("in"), .stepFinish, .text("tail")]
        )
        #expect(tail.count == 2)
        #expect(texts(tail[0].parts) == ["in"])
        #expect(tail[1].id == "preamble-1")
        #expect(texts(tail[1].parts) == ["tail"])

        let noText = MessageDisplayLogic.groupPartsByExecutionSteps([.reasoning("only")])
        #expect(noText.isEmpty)
    }

    // MARK: - mergeExecutionStepParts / markers

    @Test("mergeExecutionStepParts: маркеры источника первыми, маркеры цели убраны")
    func mergeSteps() {
        let source: [MessagePartContent] = [.text("s"), .stepStart]
        let target: [MessagePartContent] = [.stepFinish, .text("t"),
                                            .toolCall(name: "run", args: "{}",
                                                      result: nil, callID: "c")]
        let merged = MessageDisplayLogic.mergeExecutionStepParts(from: source, into: target)

        #expect(merged.count == 3)
        #expect(MessageDisplayLogic.isExecutionStepMarker(merged[0]))
        #expect(texts(merged) == ["t"])
        #expect(merged.contains { if case .toolCall = $0 { return true }; return false })

        // Источник без маркеров — цель без изменений.
        let unchanged = MessageDisplayLogic.mergeExecutionStepParts(
            from: [.text("plain")], into: target)
        #expect(unchanged.count == target.count)
    }

    @Test("isExecutionStepMarker и chatDisplayParts")
    func markerFiltering() {
        #expect(MessageDisplayLogic.isExecutionStepMarker(.stepStart))
        #expect(MessageDisplayLogic.isExecutionStepMarker(.stepFinish))
        #expect(!MessageDisplayLogic.isExecutionStepMarker(.text("x")))
        #expect(!MessageDisplayLogic.isExecutionStepMarker(.reasoning("x")))

        let filtered = MessageDisplayLogic.chatDisplayParts(
            [.text("a"), .stepStart, .stepFinish, .reasoning("r")]
        )
        #expect(filtered.count == 2)
        #expect(texts(filtered) == ["a"])
        #expect(reasoningTexts(filtered) == ["r"])
    }

    // MARK: - images

    @Test("imagesForDisplay: части приоритетнее legacy, пустые отбрасываются")
    func imagesForDisplayCases() {
        let fromParts = MessageDisplayLogic.imagesForDisplay(
            Message(role: .user, content: "",
                    parts: [.image(base64: "b64", mimeType: "image/png"),
                            .image(base64: "", mimeType: "image/png")],
                    attachedImages: [ClipboardImage(base64: "legacy", mimeType: "image/jpeg")])
        )
        #expect(fromParts.map(\.base64) == ["b64"])
        #expect(fromParts.first?.mimeType == "image/png")

        let legacy = MessageDisplayLogic.imagesForDisplay(
            Message(role: .user, content: "",
                    attachedImages: [ClipboardImage(base64: "", mimeType: "image/png"),
                                     ClipboardImage(base64: "keep", mimeType: "image/png")])
        )
        #expect(legacy.map(\.base64) == ["keep"])

        #expect(MessageDisplayLogic.imagesForDisplay(
            Message(role: .user, content: "")).isEmpty)
    }

    @Test("attachedImagesForDisplay: legacy только без image-частей")
    func attachedImagesFallback() {
        let image = ClipboardImage(base64: "legacy", mimeType: "image/png")
        let legacy = Message(role: .user, content: "", attachedImages: [image])
        #expect(MessageDisplayLogic.attachedImagesForDisplay(legacy).map(\.base64)
                == ["legacy"])

        let withParts = Message(role: .user, content: "",
                                parts: [.image(base64: "part", mimeType: "image/png")],
                                attachedImages: [image])
        #expect(MessageDisplayLogic.attachedImagesForDisplay(withParts).isEmpty)

        let noImages = Message(role: .user, content: "")
        #expect(MessageDisplayLogic.attachedImagesForDisplay(noImages).isEmpty)
    }

    @Test("withoutImageParts сохраняет порядок и убирает картинки")
    func withoutImages() {
        let parts: [MessagePartContent] = [
            .text("a"), .image(base64: "x", mimeType: "image/png"),
            .reasoning("r"), .toolCall(name: "t", args: "{}", result: nil, callID: nil)
        ]
        let filtered = MessageDisplayLogic.withoutImageParts(parts)
        #expect(filtered.count == 3)
        #expect(texts(filtered) == ["a"])
        #expect(reasoningTexts(filtered) == ["r"])
    }

    // MARK: - isEmptyAssistantShell

    @Test("isEmptyAssistantShell: каждое непустое содержимое снимает оболочку")
    func emptyShellGuards() {
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(Message(role: .user, content: "")))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", isStreaming: true)))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", content: "x")))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", parts: [.text("x")])))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(
            assistant("a", parts: [.toolCall(name: "t", args: "", result: nil, callID: nil)])))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", reasoning: "r")))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(
            assistant("a", parts: [.reasoning("r")])))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(
            assistant("a", attachedImages: [ClipboardImage(base64: "x", mimeType: "image/png")])))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(
            assistant("a", parts: [.image(base64: "x", mimeType: "image/png")])))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", tokensAdded: 1)))
        #expect(!MessageDisplayLogic.isEmptyAssistantShell(assistant("a", tokensRemoved: 1)))
        #expect(MessageDisplayLogic.isEmptyAssistantShell(assistant("a")))
    }

    // MARK: - isRedundantStreamingShell

    @Test("isRedundantStreamingShell: скрывается только пустая streaming-оболочка перед ответом")
    func redundantShell() {
        let shell = assistant("shell", isStreaming: true)
        let answer = assistant("answer", content: "done")
        #expect(MessageDisplayLogic.isRedundantStreamingShell(shell, in: [shell, answer]))

        let reasoningAnswer = assistant("answer", reasoning: "r")
        #expect(MessageDisplayLogic.isRedundantStreamingShell(
            shell, in: [shell, reasoningAnswer]))

        // Позже нет содержательного assistant.
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            shell, in: [shell, Message(role: .user, content: "q")]))

        // Само сообщение не найдено в списке.
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            shell, in: [answer]))

        // Не streaming / есть текст / есть reasoning / не assistant.
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            assistant("s"), in: [assistant("s"), answer]))
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            assistant("s", content: "x", isStreaming: true), in: [answer]))
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            assistant("s", reasoning: "r", isStreaming: true), in: [answer]))
        #expect(!MessageDisplayLogic.isRedundantStreamingShell(
            Message(role: .user, content: ""), in: [answer]))
    }

    @Test("shouldDisplay(in:): оболочка скрыта, остальные проходят")
    func shouldDisplayInList() {
        let shell = assistant("shell", isStreaming: true)
        let answer = assistant("answer", content: "done")
        let list = [shell, answer]

        #expect(!MessageDisplayLogic.shouldDisplay(shell, in: list))
        #expect(MessageDisplayLogic.shouldDisplay(answer, in: list))
        // Сообщение вне списка — обычное правило.
        #expect(!MessageDisplayLogic.shouldDisplay(assistant("missing"), in: list))
    }

    // MARK: - mergeConsecutiveThinkingOnly

    @Test("mergeConsecutiveThinkingOnly: одиночный сохраняется, пара склеивается")
    func mergeThinkingRuns() {
        #expect(MessageDisplayLogic.mergeConsecutiveThinkingOnly([]).isEmpty)

        let single = assistant("one", reasoning: "r")
        let singleResult = MessageDisplayLogic.mergeConsecutiveThinkingOnly([single])
        #expect(singleResult.map(\.id) == ["one"])

        let first = assistant("t1", parts: [.reasoning("r1"), .stepStart],
                              reasoning: "r1", startedAt: start)
        let second = assistant("t2", parts: [.reasoning("r2")],
                               reasoning: "r2", isStreaming: true)
        let merged = MessageDisplayLogic.mergeConsecutiveThinkingOnly([first, second])

        #expect(merged.count == 1)
        #expect(merged[0].id == "t2")
        #expect(merged[0].content.isEmpty)
        #expect(merged[0].reasoning == "r1\n\nr2")
        #expect(texts(merged[0].parts).isEmpty)
        #expect(reasoningTexts(merged[0].parts) == ["r1\n\nr2"])
        #expect(!hasStepMarker(merged[0].parts))
        #expect(!merged[0].isFinished)
        #expect(merged[0].reasoningStartedAt == start)
    }

    @Test("mergeConsecutiveThinkingOnly: границы и хвостовой буфер")
    func mergeThinkingBoundaries() {
        let user = Message(role: .user, content: "q")
        let first = assistant("t1", reasoning: "r1")
        let second = assistant("t2", reasoning: "r2")
        let third = assistant("t3", reasoning: "r3")

        let result = MessageDisplayLogic.mergeConsecutiveThinkingOnly(
            [first, user, second, third])

        #expect(result.count == 3)
        #expect(result[0].id == "t1")
        #expect(result[1].role == .user)
        #expect(result[2].id == "t3")
        #expect(result[2].reasoning == "r2\n\nr3")
    }

    // MARK: - mergedMessage

    @Test("mergedMessage: id последнего, reasoning первым, служебные части убраны")
    func mergedMessageFields() {
        let first = assistant("a1", parts: [
            .stepStart, .text("one"), .routeInfo(chips: ["x"]),
            .compiledContext("ctx"), .reasoning("r1")
        ], reasoning: "r1", startedAt: start)
        let second = assistant("a2", parts: [
            .toolCall(name: "run", args: "{}", result: nil, callID: "c"),
            .image(base64: "b64", mimeType: "image/png"), .stepFinish
        ], reasoning: "r2", endedAt: end)

        let merged = MessageDisplayLogic.mergedMessage(from: [first, second])

        #expect(merged.id == "a2")
        #expect(merged.role == .assistant)
        #expect(merged.content.isEmpty)
        #expect(merged.reasoning == "r1\n\nr2")
        #expect(reasoningTexts(merged.parts) == ["r1\n\nr2"])
        #expect(texts(merged.parts) == ["one"])
        #expect(!hasStepMarker(merged.parts))
        #expect(merged.isFinished)
        #expect(merged.reasoningStartedAt == start)
    }

    @Test("mergedMessage: без reasoning, streaming и fallback времени старта")
    func mergedMessageEdges() {
        let first = assistant("a1", content: "x")
        let second = assistant("a2", content: "y", isStreaming: true, startedAt: end)

        let merged = MessageDisplayLogic.mergedMessage(from: [first, second])

        #expect(merged.reasoning.isEmpty)
        #expect(reasoningTexts(merged.parts).isEmpty)
        #expect(!merged.isFinished)
        #expect(merged.reasoningStartedAt == end)
    }

    // MARK: - hasVisibleAnswer

    @Test("hasVisibleAnswer: текст/тул — да, только reasoning — нет")
    func visibleAnswer() {
        #expect(MessageDisplayLogic.hasVisibleAnswer(assistant("a", content: "x")))
        #expect(MessageDisplayLogic.hasVisibleAnswer(
            assistant("a", parts: [.toolCall(name: "t", args: "", result: nil, callID: nil)])))
        #expect(!MessageDisplayLogic.hasVisibleAnswer(assistant("a", reasoning: "r")))
        #expect(!MessageDisplayLogic.hasVisibleAnswer(assistant("a")))
    }
}
