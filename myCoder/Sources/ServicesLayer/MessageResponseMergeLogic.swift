import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageResponseMergeLogic {

    /// - Input: `existing`, `serverParts`, `serverText`, `streamingText`.
    /// - Output: (content, reasoning, parts) слитого сообщения.
    /// - What: разрешает текст и синхронизирует части.
    /// - Dependencies: `upsertTextPart`
    package static func mergedAssistantMessage(
        existing: Message,
        serverParts: [MimoMessagePart]?,
        serverText: String,
        streamingText: String
    ) -> (content: String, reasoning: String, parts: [MessagePartContent]) {
        let resolvedContent = resolvedText(
            serverText: serverText,
            existingContent: existing.content,
            streamingText: streamingText
        )

        if let serverParts, !serverParts.isEmpty {
            let parsed = parts(from: serverParts)
            let reasoning = parsed.reasoning.isEmpty ? existing.reasoning : parsed.reasoning
            return (resolvedContent, reasoning, deduplicatedParts(parsed.parts))
        }

        var parts = existing.parts
        if !resolvedContent.isEmpty {
            upsertTextPart(&parts, text: resolvedContent)
        }
        if !existing.reasoning.isEmpty {
            upsertReasoningPart(&parts, text: existing.reasoning)
        }
        return (resolvedContent, existing.reasoning, deduplicatedParts(parts))
    }

    /// - Input: три источника текста.
    /// - Output: приоритетный текст.
    /// - What: серверный, затем существующий, затем стриминговый.
    /// - Dependencies: нет.
    package static func resolvedText(serverText: String, existingContent: String, streamingText: String) -> String {
        if !serverText.isEmpty { return serverText }
        if !existingContent.isEmpty { return existingContent }
        return streamingText
    }

    /// - Input: части и текст.
    /// - Output: нет.
    /// - What: заменяет последнюю текстовую часть или добавляет новую.
    /// - Dependencies: `MessagePartContent`.
    package static func upsertTextPart(_ parts: inout [MessagePartContent], text: String) {
        guard !text.isEmpty else { return }
        if let index = parts.lastIndex(where: {
            if case .text = $0 { return true }
            return false
        }) {
            parts[index] = .text(text)
        } else {
            parts.append(.text(text))
        }
    }

    /// - Input: части и текст.
    /// - Output: нет.
    /// - What: заменяет последнюю reasoning-часть или добавляет новую.
    /// - Dependencies: `MessagePartContent`.
    package static func upsertReasoningPart(_ parts: inout [MessagePartContent], text: String) {
        guard !text.isEmpty else { return }
        if let index = parts.lastIndex(where: {
            if case .reasoning = $0 { return true }
            return false
        }) {
            parts[index] = .reasoning(text)
        } else {
            parts.insert(.reasoning(text), at: 0)
        }
    }

    /// Поставить/заменить спойлер сборки контекста в начале сообщения.
    ///
    /// - Input: `parts` — части сообщения; `report` — отчёт сборки.
    /// - Output: нет (мутирует `parts`).
    /// - What: убирает прежнюю часть `.contextAssembly` (retry) и вставляет
    ///   новую первой, чтобы спойлер стоял над ответом; пустой отчёт не
    ///   добавляет пустой спойлер.
    /// - Dependencies: `MessagePartContent`.
    package static func upsertContextAssemblyPart(
        _ parts: inout [MessagePartContent],
        report: ContextAssemblyReport
    ) {
        parts.removeAll { part in
            if case .contextAssembly = part { return true }
            return false
        }
        guard report.hasEntries else { return }
        parts.insert(.contextAssembly(report), at: 0)
    }

    /// - Input: current assistant display parts and the new timeline.
    /// - Output: replacement with attempt-owned context, routing and retry metadata preserved.
    /// - What: keeps the context report above the timeline, retry before its last answer,
    ///   and the actual compiled context and route receipt across each live replacement.
    /// - Dependencies: preservingContextAssemblyParts, preservingAttemptFooterParts, AssistantTurnPartsLogic.
    package static func mergedDisplayParts(
        existing: [MessagePartContent],
        into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        let timeline = AssistantTurnPartsLogic.preservingRetryNotes(
            from: existing,
            into: preservingContextAssemblyParts(from: existing, into: replacement)
        )
        return preservingAttemptFooterParts(from: existing, into: timeline)
    }

    /// - Input: current owned message parts and replacement timeline.
    /// - Output: current timeline plus the missing attempt receipts, at most one of each kind.
    /// - What: a live text or tool event must not erase the already recorded compiled context
    ///   and route; explicit replacement receipts win, and no old model content is copied.
    /// - Dependencies: MessagePartContent.
    private static func preservingAttemptFooterParts(
        from existing: [MessagePartContent], into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        var parts = replacement
        for part in existing {
            switch part {
            case .compiledContext:
                if !parts.contains(where: {
                    if case .compiledContext = $0 { return true }
                    return false
                }) { parts.append(part) }
            case .routeInfo:
                if !parts.contains(where: {
                    if case .routeInfo = $0 { return true }
                    return false
                }) { parts.append(part) }
            default:
                break
            }
        }
        return parts
    }

    /// Сохранить спойлер сборки контекста при перезаписи таймлайна.
    ///
    /// - Input: `existing` — текущие части сообщения; `replacement` — новый
    ///   набор частей (текст/рассуждение/тулы).
    /// - Output: части с сохранённой частью `.contextAssembly` из `existing`.
    /// - What: стриминг и финальный merge часто заменяют `message.parts`
    ///   целиком; без переноса спойлер исчезал после первого же тика. Если
    ///   замена уже содержит свой отчёт, дубль не добавляется.
    /// - Dependencies: `MessagePartContent`.
    package static func preservingContextAssemblyParts(
        from existing: [MessagePartContent],
        into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        guard !replacement.contains(where: isContextAssemblyPart) else { return replacement }
        guard let kept = existing.first(where: isContextAssemblyPart) else { return replacement }
        return [kept] + replacement
    }

    /// Является ли часть спойлером сборки контекста.
    ///
    /// - Input: `part` — часть сообщения.
    /// - Output: true для `.contextAssembly`.
    /// - What: единая проверка для переноса между заменами частей.
    /// - Dependencies: `MessagePartContent`.
    package static func isContextAssemblyPart(_ part: MessagePartContent) -> Bool {
        if case .contextAssembly = part { return true }
        return false
    }

    /// - Input: части.
    /// - Output: части без повторов.
    /// - What: схлопывает повторные части по виду.
    /// - Dependencies: `MessagePartContent`.
    package static func deduplicatedParts(_ parts: [MessagePartContent]) -> [MessagePartContent] {
        var result: [MessagePartContent] = []
        for part in parts {
            switch part {
            case .text(let text):
                if case .text(let previous)? = result.last, previous == text { continue }
                if result.contains(where: {
                    if case .text(let existing) = $0 { return existing == text }
                    return false
                }) {
                    continue
                }
                result.append(.text(text))
            case .reasoning(let text):
                if case .reasoning(let previous)? = result.last, previous == text { continue }
                result.append(.reasoning(text))
            default:
                result.append(part)
            }
        }
        return result
    }

    /// - Input: captured attempt text, reasoning/timeline, usage, raw receipts and failure note.
    /// - Output: exact owned terminal partial row; caller publishes the failed phase after the write.
    /// - What: retains observed model content, completed tool parts and a separate host notice for explicit retry.
    /// - Dependencies: AssistantTurnPartsLogic, mergedDisplayParts, Message.finishInterrupted.
    package static func finalizeInterruptedTransportReply(
        _ message: inout Message, finalText: String, reasoning: String,
        timeline: [MessagePartContent], usage: UsageCapture?, rawEvents: [String],
        failureNotice: String, reasoningStartedAt: Date?, finishedAt: Date
    ) {
        let replacement = AssistantTurnPartsLogic.directStreamingParts(
            timeline: timeline, reasoning: reasoning, answer: finalText)
        var parts = mergedDisplayParts(existing: message.parts, into: replacement)
        // Never insert the host's interruption reason into the answer itself.
        let note = AssistantTurnPartsLogic.retryNotePrefix + " " + failureNotice
        if !parts.contains(where: {
            if case .orchestratorNote(let text) = $0 { return text == note }
            return false
        }) { parts.append(.orchestratorNote(note)) }
        message.content = ToolProtocolStripping.visibleText(from: finalText)
        message.reasoning = reasoning
        message.reasoningStartedAt = reasoning.isEmpty ? nil : reasoningStartedAt
        message.reasoningEndedAt = reasoning.isEmpty ? nil : finishedAt
        message.usage = usage
        message.rawResponses = rawEvents.isEmpty ? nil : rawEvents
        message.parts = parts
        message.finishInterrupted()
    }

    /// - Input: assistant snapshot, streaming sources and optional replacement parts.
    /// - Output: a terminal message with sanitized text and a durable Stop marker.
    /// - What: keep visible text, not an unfinished tool draft; never execute it.
    /// - Dependencies: `stoppedDisplayText`, `Message.finishInterrupted`, `upsertTextPart`.
    package static func finalizeStoppedResponse(
        _ message: inout Message,
        streamingText: String,
        finalText: String? = nil,
        placeholder: String,
        replacementParts: [MessagePartContent]? = nil
    ) {
        var kept = stoppedDisplayText(content: message.content, parts: message.parts,
                                      streamingText: streamingText, finalText: finalText,
                                      placeholder: placeholder)
        // Status stripping remains strict for every unknown or host-written
        // body. Only the actual direct provider receipt may survive it.
        let providerWaiting = message.directWaitingProviderText
        if kept.utf8.elementsEqual(placeholder.utf8), let providerWaiting {
            kept = providerWaiting
        }
        message.finishInterrupted()
        if providerWaiting?.utf8.elementsEqual(kept.utf8) != true { message.content = kept }
        if let replacementParts { message.parts = replacementParts }
        upsertTextPart(&message.parts, text: kept)
    }

    /// Текст для остановленного хода: самый полный из доступных источников,
    /// очищенный от сырого протокола и статус-строк. Заглушка — только когда
    /// пусто везде (P0 2026-12-13: проза терялась, в БД оставалась одна
    /// «Генерация остановлена» при выполненном плане).
    ///
    /// - Input: `content` сообщения, его части, буфер стрима, `finalText` хода.
    /// - Output: видимый текст или `placeholder`.
    /// - What: каждый кандидат проходит `ToolProtocolStripping.visibleText`,
    ///   ведущие статус-строки «⚙️…»/«⏳…» отбрасываются; побеждает самый
    ///   длинный непустой кандидат.
    /// - Dependencies: `ToolProtocolStripping`, `MessagePartContent`.
    package static func stoppedDisplayText(
        content: String,
        parts: [MessagePartContent],
        streamingText: String,
        finalText: String?,
        placeholder: String
    ) -> String {
        var candidates: [String] = [content, finalText ?? "", streamingText]
        let partsText = parts.compactMap { part -> String? in
            if case .text(let text) = part, !text.isEmpty { return text }
            return nil
        }.joined(separator: "\n\n")
        candidates.append(partsText)

        let cleaned = candidates
            .map(sanitizedStoppedCandidate)
            .filter { !$0.isEmpty }
        guard let longest = cleaned.max(by: { $0.count < $1.count }) else {
            return placeholder
        }
        return longest
    }

    /// - Input: сырой текст.
    /// - Output: видимый очищенный текст.
    /// - What: снимает протоколы и служебные ⚙️/⏳-строки.
    /// - Dependencies: `ToolProtocolStripping`.
    private static func sanitizedStoppedCandidate(_ raw: String) -> String {
        let visible = ToolProtocolStripping.visibleText(from: raw)
        var lines = visible.components(separatedBy: "\n")
        while let first = lines.first,
              first.hasPrefix("⚙️") || first.hasPrefix("⏳") {
            lines.removeFirst()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: сообщение.
    /// - Output: reasoning для показа.
    /// - What: дедуплицирует reasoning и при наличии видимого текста дополнительно чистит.
    /// - Dependencies: `MessageDisplayLogic.deduplicatedReasoning`, `visibleText`.
    package static func reasoningForDisplay(_ message: Message) -> String {
        let reasoning = MessageDisplayLogic.deduplicatedReasoning(message)
        let visible = visibleText(message)
        guard !reasoning.isEmpty, !visible.isEmpty else { return reasoning }

        let normalizedReasoning = normalize(reasoning)
        let normalizedVisible = normalize(visible)
        if normalizedReasoning == normalizedVisible { return "" }
        if normalizedVisible.count > 80, normalizedReasoning.hasPrefix(normalizedVisible.prefix(120)) {
            return ""
        }
        return reasoning
    }

    /// - Input: сообщение.
    /// - Output: склеенные текстовые части.
    /// - What: собирает непустые `.text`.
    /// - Dependencies: `MessagePartContent`.
    package static func visibleText(_ message: Message) -> String {
        var chunks: [String] = []
        for part in message.parts {
            if case .text(let value) = part, !value.isEmpty { chunks.append(value) }
        }
        if chunks.isEmpty, !message.content.isEmpty { chunks.append(message.content) }
        return chunks.joined(separator: "\n\n")
    }

    /// - Input: части сервера.
    /// - Output: части сообщения и склеенный reasoning.
    /// - What: маппит каждую часть и собирает reasoning-чанки.
    /// - Dependencies: `MimoMessagePart`, `MessagePartContent`.
    private static func parts(from serverParts: [MimoMessagePart]) -> (parts: [MessagePartContent], reasoning: String) {
        var parts: [MessagePartContent] = []
        var reasoningChunks: [String] = []

        for part in serverParts {
            switch part {
            case .text(let text):
                parts.append(.text(text))
            case .reasoning(let text):
                reasoningChunks.append(text)
                parts.append(.reasoning(text))
            case .stepStart:
                parts.append(.stepStart)
            case .stepFinish:
                parts.append(.stepFinish)
            case .toolInvocation(let name, let input, let result, let callID):
                parts.append(.toolCall(name: name, args: input ?? "{}", result: result, callID: callID))
            case .image(let mediaType, let data):
                parts.append(.image(base64: data, mimeType: mediaType))
            case .other:
                break
            }
        }

        return (parts, reasoningChunks.joined(separator: "\n\n"))
    }

    /// - Input: текст.
    /// - Output: trimmed-текст с `\n` вместо `\r\n`.
    /// - What: нормализует переводы строк.
    /// - Dependencies: нет.
    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }
}
