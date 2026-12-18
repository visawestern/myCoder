import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageDisplayLogic {

    /// - Input: сообщения.
    /// - Output: сообщения для показа.
    /// - What: сливает thinking-only, складывает reasoning в следующий ответ и фильтрует скрытые.
    /// - Dependencies: `mergeConsecutiveThinkingOnly`, `foldThinkingIntoFollowingReply`, `consolidateReasoningByTurn`, `shouldDisplay`.
    package static func messagesForDisplay(_ messages: [Message]) -> [Message] {
        let merged = mergeConsecutiveThinkingOnly(messages)
        let folded = foldThinkingIntoFollowingReply(merged)
        let consolidated = consolidateReasoningByTurn(folded)
        return consolidated.filter { shouldDisplay($0, in: consolidated) }
    }

    /// A single answer can arrive as several assistant messages (one per tool
    /// round). The user-facing reasoning spoiler must stay one block per turn,
    /// so every chunk is moved to the first assistant message of the turn and
    /// stripped from the later ones. User messages mark turn boundaries.
    /// - Input: `messages` — [Message]
    /// - Output: [Message]
    /// - What: A single answer can arrive as several assistant messages (one per tool round). The user-facing reasoning spoiler must stay one block per turn, so every chunk is moved to the first assistant message of the turn and stripped from the later ones. User messages mark turn boundaries.
    /// - Dependencies: `Message`
    package static func consolidateReasoningByTurn(_ messages: [Message]) -> [Message] {
        var result = messages
        var turnStart: Int?

        /// - Input: `end` — конец хода.
        /// - Output: нет.
        /// - What: консолидирует reasoning нескольких assistant-сообщений хода, сохраняя живой стриминг.
        /// - Dependencies: `turnStart`, `result`.
        func flushTurn(until end: Int) {
            guard let start = turnStart else { return }
            turnStart = nil

            let assistantIndices = (start..<end).filter { result[$0].role == .assistant }
            guard assistantIndices.count > 1 else { return }
            // Keep live reasoning in the streaming bubble: moving it to an
            // already-finished message would collapse the spoiler mid-turn.
            guard !assistantIndices.contains(where: { result[$0].isStreaming }) else { return }

            var chunks: [String] = []
            var startedAt: Date?
            var endedAt: Date?
            for index in assistantIndices {
                let message = result[index]
                appendReasoning(message.reasoning, into: &chunks)
                for part in message.parts {
                    if case .reasoning(let text) = part {
                        appendReasoning(text, into: &chunks)
                    }
                }
                if startedAt == nil { startedAt = message.reasoningStartedAt }
                if let messageEnd = message.reasoningEndedAt { endedAt = messageEnd }
            }
            guard !chunks.isEmpty else { return }

            let combined = chunks.joined(separator: "\n\n")
            let anchor = assistantIndices[0]
            result[anchor] = attachingReasoning(
                combined,
                to: result[anchor],
                startedAt: startedAt,
                endedAt: endedAt
            )
            for index in assistantIndices.dropFirst() {
                result[index] = removingReasoning(from: result[index])
            }
        }

        for (index, message) in messages.enumerated() where message.role == .user {
            flushTurn(until: index)
            turnStart = index + 1
        }
        flushTurn(until: messages.count)
        return result
    }

    /// - Input: `message`.
    /// - Output: true при видимом тексте или tool-вызовах.
    /// - What: объединяет две проверки.
    /// - Dependencies: `hasVisibleText`, `hasToolCalls`.
    package static func hasVisibleAnswer(_ message: Message) -> Bool {
        hasVisibleText(message) || hasToolCalls(message)
    }

    /// - Input: `message`.
    /// - Output: reasoning без повторяющихся чанков.
    /// - What: собирает reasoning сообщения и reasoning-частей, отбрасывая дубли.
    /// - Dependencies: `appendReasoning`.
    package static func deduplicatedReasoning(_ message: Message) -> String {
        var chunks: [String] = []
        appendReasoning(message.reasoning, into: &chunks)
        for part in message.parts {
            if case .reasoning(let text) = part {
                appendReasoning(text, into: &chunks)
            }
        }
        return chunks.joined(separator: "\n\n")
    }

    /// - Input: сообщения.
    /// - Output: сообщения, где thinking-only слит со следующим ответом.
    /// - What: идёт по списку и объединяет пару thinking+reply.
    /// - Dependencies: `combinedReasoning`, `attachingReasoning`, `removingReasoning`.
    package static func foldThinkingIntoFollowingReply(_ messages: [Message]) -> [Message] {
        var result: [Message] = []
        var index = 0

        while index < messages.count {
            let current = messages[index]
            if index + 1 < messages.count,
               isThinkingOnly(current),
               messages[index + 1].role == .assistant,
               hasVisibleText(messages[index + 1]) {
                var reply = messages[index + 1]
                let combined = combinedReasoning(from: current, and: reply)
                reply.reasoning = combined
                reply.parts.removeAll { part in
                    if case .reasoning = part { return true }
                    return false
                }
                if !combined.isEmpty {
                    reply.parts.insert(.reasoning(combined), at: 0)
                }
                reply.parts = mergeExecutionStepParts(from: current.parts, into: reply.parts)
                result.append(reply)
                index += 2
                continue
            }

            if isThinkingOnly(current), !hasReasoningContent(current), !current.isStreaming {
                index += 1
                continue
            }

            result.append(current)
            index += 1
        }

        return result
    }

    /// - Input: thinking-сообщение и ответ.
    /// - Output: склеенный reasoning обоих.
    /// - What: дедуплицирует каждый и соединяет через пустую строку.
    /// - Dependencies: `deduplicatedReasoning`, `appendReasoning`.
    private static func combinedReasoning(from thinking: Message, and reply: Message) -> String {
        var chunks: [String] = []
        appendReasoning(deduplicatedReasoning(thinking), into: &chunks)
        appendReasoning(deduplicatedReasoning(reply), into: &chunks)
        return chunks.joined(separator: "\n\n")
    }

    /// - Input: `message`.
    /// - Output: true, если assistant без текста, тулов, картинок и токенов.
    /// - What: проверяет отсутствие любого видимого содержимого.
    /// - Dependencies: `hasVisibleText`, `hasToolCalls`, `hasImageParts`.
    package static func isThinkingOnly(_ message: Message) -> Bool {
        guard message.role == .assistant else { return false }
        if hasVisibleText(message) { return false }
        if hasToolCalls(message) { return false }
        if message.attachedImages?.isEmpty == false { return false }
        if hasImageParts(message) { return false }
        if message.tokensAdded != nil || message.tokensRemoved != nil { return false }

        if hasReasoningContent(message) { return true }
        if hasStepMarkers(message) { return true }
        if message.isStreaming && message.content.isEmpty && message.reasoning.isEmpty {
            return true
        }
        return false
    }

    /// - Input: `message`.
    /// - Output: true, если сообщение стоит показывать.
    /// - What: thinking-only показывается при reasoning/стриминге/маркерах, остальные — если не пустая оболочка.
    /// - Dependencies: `isThinkingOnly`, `hasReasoningContent`, `hasStepMarkers`, `isEmptyAssistantShell`.
    package static func shouldDisplay(_ message: Message) -> Bool {
        if message.role != .assistant { return true }
        if isThinkingOnly(message) {
            return hasReasoningContent(message) || message.isStreaming || hasStepMarkers(message)
        }
        return !isEmptyAssistantShell(message)
    }

    /// - Input: части сообщения.
    /// - Output: сегменты по шагам выполнения.
    /// - What: копит преамбулу и части шагов, разрезая по маркерам.
    /// - Dependencies: `flushPreamble`, `ExecutionStepSegment`.
    package static func groupPartsByExecutionSteps(_ parts: [MessagePartContent]) -> [ExecutionStepSegment] {
        var segments: [ExecutionStepSegment] = []
        var stepIndex = 0
        var buffer: [MessagePartContent] = []
        var inStep = false

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет накопленную преамбулу сегментом шага 0.
        /// - Dependencies: `buffer`, `segments`.
        func flushPreamble() {
            guard !buffer.isEmpty else { return }
            segments.append(
                ExecutionStepSegment(
                    id: "preamble-\(segments.count)",
                    stepNumber: 0,
                    isComplete: true,
                    isActive: false,
                    parts: buffer
                )
            )
            buffer = []
        }

        for part in parts {
            switch part {
            case .stepStart:
                flushPreamble()
                stepIndex += 1
                inStep = true
            case .stepFinish:
                segments.append(
                    ExecutionStepSegment(
                        id: "step-\(stepIndex)-\(segments.count)",
                        stepNumber: stepIndex,
                        isComplete: true,
                        isActive: false,
                        parts: buffer
                    )
                )
                buffer = []
                inStep = false
            case .reasoning:
                continue
            default:
                buffer.append(part)
            }
        }

        if !buffer.isEmpty {
            if inStep, stepIndex > 0 {
                segments.append(
                    ExecutionStepSegment(
                        id: "step-\(stepIndex)-active",
                        stepNumber: stepIndex,
                        isComplete: false,
                        isActive: true,
                        parts: buffer
                    )
                )
            } else {
                flushPreamble()
            }
        }

        return segments
    }

    /// - Input: исходные части и целевые.
    /// - Output: целевые части с добавленными маркерами шагов и context-частями.
    /// - What: переносит маркеры выполнения и части сборки контекста.
    /// - Dependencies: `isExecutionStepMarker`, `MessageResponseMergeLogic.isContextAssemblyPart`.
    package static func mergeExecutionStepParts(
        from source: [MessagePartContent],
        into target: [MessagePartContent]
    ) -> [MessagePartContent] {
        let markers = source.filter(isExecutionStepMarker)
        let contextParts = source.filter(MessageResponseMergeLogic.isContextAssemblyPart)
        guard !markers.isEmpty || !contextParts.isEmpty else { return target }

        var merged = markers
        // Спойлер сборки контекста не теряется при сворачивании thinking-
        // сообщения в ответ; дубль не добавляется.
        let missingContext = contextParts.filter { candidate in
            !target.contains(where: MessageResponseMergeLogic.isContextAssemblyPart)
                && candidate.id == contextParts.first?.id
        }
        merged.append(contentsOf: missingContext)
        for part in target where !isExecutionStepMarker(part)
            && !(MessageResponseMergeLogic.isContextAssemblyPart(part) && !missingContext.isEmpty) {
            merged.append(part)
        }
        return merged
    }

    /// - Input: `part`.
    /// - Output: true для `.stepStart`/`.stepFinish`.
    /// - What: классифицирует служебные маркеры шага.
    /// - Dependencies: `MessagePartContent`.
    package static func isExecutionStepMarker(_ part: MessagePartContent) -> Bool {
        if case .stepStart = part { return true }
        if case .stepFinish = part { return true }
        return false
    }

    /// - Input: части.
    /// - Output: части без служебных маркеров шагов.
    /// - What: фильтрует `isExecutionStepMarker`.
    /// - Dependencies: `isExecutionStepMarker`.
    package static func chatDisplayParts(_ parts: [MessagePartContent]) -> [MessagePartContent] {
        parts.filter { !isExecutionStepMarker($0) }
    }

    /// - Input: сообщение и все сообщения.
    /// - Output: true, если сообщение не лишняя стриминг-оболочка.
    /// - What: отбрасывает избыточные оболочки и делегирует базовой проверке.
    /// - Dependencies: `isRedundantStreamingShell`, `shouldDisplay`.
    package static func shouldDisplay(_ message: Message, in allMessages: [Message]) -> Bool {
        if isRedundantStreamingShell(message, in: allMessages) { return false }
        return shouldDisplay(message)
    }

    /// - Input: `message`.
    /// - Output: true, если есть image-части.
    /// - What: ищет `.image` среди частей.
    /// - Dependencies: `MessagePartContent`.
    package static func hasImageParts(_ message: Message) -> Bool {
        message.parts.contains { part in
            if case .image = part { return true }
            return false
        }
    }

    /// Legacy `attachedImages` are ignored when the same images already live in `parts`.
    /// - Input: `message` — Message
    /// - Output: [ClipboardImage]
    /// - What: Legacy `attachedImages` are ignored when the same images already live in `parts`.
    /// - Dependencies: `Message`, `ClipboardImage`
    package static func attachedImagesForDisplay(_ message: Message) -> [ClipboardImage] {
        guard !hasImageParts(message), let attached = message.attachedImages else { return [] }
        return attached
    }

    /// Все картинки, которые должно показать сообщение (C5).
    ///
    /// Вход: `message` — сообщение с `.image`-частями или legacy
    /// `attachedImages`.
    /// Выход: непустые картинки в порядке частей; если частей нет — legacy
    /// вложения.
    /// Зависимости: `MessagePartContent`, `ClipboardImage`.
    /// - Input: `message` — Message
    /// - Output: [ClipboardImage]
    /// - What: Все картинки, которые должно показать сообщение (C5).
    /// - Dependencies: `Message`, `ClipboardImage`
    package static func imagesForDisplay(_ message: Message) -> [ClipboardImage] {
        let fromParts: [ClipboardImage] = message.parts.compactMap { part in
            guard case .image(let base64, let mimeType) = part, !base64.isEmpty else {
                return nil
            }
            return ClipboardImage(base64: base64, mimeType: mimeType)
        }
        if !fromParts.isEmpty { return fromParts }
        return (message.attachedImages ?? []).filter { !$0.base64.isEmpty }
    }

    /// Части сообщения без картинок — их рисует коллаж, а не вертикальный
    /// текстовый поток (C5).
    ///
    /// Вход: `parts` — части сообщения.
    /// Выход: тот же порядок без `.image`.
    /// Зависимости: `MessagePartContent`.
    /// - Input: `parts` — [MessagePartContent]
    /// - Output: [MessagePartContent]
    /// - What: Части сообщения без картинок — их рисует коллаж, а не вертикальный текстовый поток (C5).
    /// - Dependencies: `MessagePartContent`
    package static func withoutImageParts(_ parts: [MessagePartContent]) -> [MessagePartContent] {
        parts.filter { part in
            if case .image = part { return false }
            return true
        }
    }

    /// - Input: `message`.
    /// - Output: true для пустой assistant-оболочки без содержимого.
    /// - What: проверяет стриминг, текст, тулы, reasoning, картинки и токены.
    /// - Dependencies: `hasVisibleText`, `hasToolCalls`, `hasReasoningContent`.
    package static func isEmptyAssistantShell(_ message: Message) -> Bool {
        guard message.role == .assistant else { return false }
        if message.isStreaming { return false }
        if hasVisibleText(message) { return false }
        if hasToolCalls(message) { return false }
        if hasReasoningContent(message) { return false }
        if message.attachedImages?.isEmpty == false { return false }
        if hasImageParts(message) { return false }
        if message.tokensAdded != nil || message.tokensRemoved != nil { return false }
        if message.parts.contains(where: MessageResponseMergeLogic.isContextAssemblyPart) { return false }
        return true
    }

    /// - Input: сообщение и список сообщений.
    /// - Output: true, если стриминг-оболочка пуста и ниже есть содержательный ответ.
    /// - What: ищет сообщение и проверяет последующие assistant-сообщения.
    /// - Dependencies: `hasVisibleAnswer`, `hasReasoningContent`.
    package static func isRedundantStreamingShell(_ message: Message, in messages: [Message]) -> Bool {
        guard message.role == .assistant, message.isStreaming else { return false }
        guard !hasVisibleAnswer(message), !hasReasoningContent(message) else { return false }
        guard let idx = messages.firstIndex(where: { $0.id == message.id }) else { return false }
        return messages[(idx + 1)...].contains { $0.role == .assistant && (hasVisibleAnswer($0) || hasReasoningContent($0)) }
    }

    /// - Input: сообщения.
    /// - Output: сообщения с объединёнными подряд thinking-only.
    /// - What: копит буфер и сбрасывает его в одно сообщение.
    /// - Dependencies: `flushBuffer`, `mergedMessage`.
    package static func mergeConsecutiveThinkingOnly(_ messages: [Message]) -> [Message] {
        var result: [Message] = []
        var buffer: [Message] = []

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет буфер как есть (один) или как mergedMessage.
        /// - Dependencies: `buffer`, `mergedMessage`, `result`.
        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            if buffer.count == 1 {
                result.append(buffer[0])
            } else {
                result.append(mergedMessage(from: buffer))
            }
            buffer = []
        }

        for message in messages {
            if isThinkingOnly(message) {
                buffer.append(message)
            } else {
                flushBuffer()
                result.append(message)
            }
        }
        flushBuffer()
        return result
    }

    /// - Input: подряд идущие thinking-only сообщения.
    /// - Output: одно объединённое сообщение.
    /// - What: склеивает reasoning, части, токены и время начала/конца.
    /// - Dependencies: `Message`.
    package static func mergedMessage(from messages: [Message]) -> Message {
        guard let first = messages.first, let last = messages.last else {
            return messages[0]
        }

        var reasoningChunks: [String] = []
        var extraParts: [MessagePartContent] = []

        for message in messages {
            appendReasoning(message.reasoning, into: &reasoningChunks)
            for part in message.parts {
                switch part {
                case .reasoning(let text):
                    appendReasoning(text, into: &reasoningChunks)
                case .stepStart, .stepFinish:
                    continue
                case .text, .toolCall, .image, .orchestratorNote, .contextAssembly:
                    extraParts.append(part)
                case .routeInfo:
                    // Route metadata renders in the header chips only.
                    continue
                case .compiledContext:
                    // The point context has its own button under the message.
                    continue
                }
            }
        }

        let combinedReasoning = reasoningChunks.joined(separator: "\n\n")
        var parts: [MessagePartContent] = []
        if !combinedReasoning.isEmpty {
            parts.append(.reasoning(combinedReasoning))
        }
        parts.append(contentsOf: extraParts)

        return Message(
            id: last.id,
            role: .assistant,
            content: "",
            parts: parts,
            reasoning: combinedReasoning,
            isFinished: !messages.contains(where: \.isStreaming),
            reasoningStartedAt: first.reasoningStartedAt ?? last.reasoningStartedAt
        )
    }

    /// - Input: `message`.
    /// - Output: true, если content содержит непробельные символы.
    /// - What: ранний выход на первом непробельном символе.
    /// - Dependencies: `Message`.
    private static func hasVisibleText(_ message: Message) -> Bool {
        // A6 (ревью 2026-12-13): ранний выход на первом непробельном символе.
        // trimmingCharacters копировал весь текст ответа несколько раз на
        // каждую строку ленты в каждом тике стрима.
        if message.content.contains(where: { !$0.isWhitespace }) {
            return true
        }
        return message.parts.contains { part in
            if case .text(let text) = part, !text.isEmpty { return true }
            return false
        }
    }

    /// - Input: `message`.
    /// - Output: true при наличии toolCall-части.
    /// - What: ищет `.toolCall` среди частей.
    /// - Dependencies: `MessagePartContent`.
    private static func hasToolCalls(_ message: Message) -> Bool {
        message.parts.contains { part in
            if case .toolCall = part { return true }
            return false
        }
    }

    /// - Input: `message`.
    /// - Output: true при непустом reasoning.
    /// - What: проверяет поле reasoning и reasoning-части.
    /// - Dependencies: `Message`.
    private static func hasReasoningContent(_ message: Message) -> Bool {
        if message.reasoning.contains(where: { !$0.isWhitespace }) {
            return true
        }
        return message.parts.contains { part in
            if case .reasoning(let text) = part, !text.isEmpty { return true }
            return false
        }
    }

    /// - Input: `message`.
    /// - Output: true при stepStart/stepFinish.
    /// - What: ищет маркеры шагов среди частей.
    /// - Dependencies: `MessagePartContent`.
    private static func hasStepMarkers(_ message: Message) -> Bool {
        message.parts.contains { part in
            if case .stepStart = part { return true }
            if case .stepFinish = part { return true }
            return false
        }
    }

    /// - Input: reasoning, сообщение, время начала/конца.
    /// - Output: копия с присвоенным reasoning.
    /// - What: обновляет reasoning и части, сохраняя время.
    /// - Dependencies: `Message`.
    private static func attachingReasoning(_ reasoning: String,
                                           to message: Message,
                                           startedAt: Date?,
                                           endedAt: Date?) -> Message {
        var copy = message
        copy.reasoning = reasoning
        var parts = message.parts.filter { part in
            if case .reasoning = part { return false }
            return true
        }
        parts.insert(.reasoning(reasoning), at: 0)
        copy.parts = parts
        copy.reasoningStartedAt = startedAt ?? message.reasoningStartedAt
        copy.reasoningEndedAt = endedAt ?? message.reasoningEndedAt
        return copy
    }

    /// - Input: `message`.
    /// - Output: копия без reasoning.
    /// - What: очищает поле и удаляет reasoning-части.
    /// - Dependencies: `Message`.
    private static func removingReasoning(from message: Message) -> Message {
        var copy = message
        copy.reasoning = ""
        copy.parts = message.parts.filter { part in
            if case .reasoning = part { return false }
            return true
        }
        copy.reasoningStartedAt = nil
        copy.reasoningEndedAt = nil
        return copy
    }

    /// - Input: текст и накопитель.
    /// - Output: нет.
    /// - What: добавляет trimmed-чанк, если он непустой и не равен последнему.
    /// - Dependencies: нет.
    private static func appendReasoning(_ text: String, into chunks: inout [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if chunks.last != trimmed {
            chunks.append(trimmed)
        }
    }
}
