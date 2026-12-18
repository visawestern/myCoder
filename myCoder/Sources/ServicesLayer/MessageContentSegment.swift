import SwiftUI
import MyCoderCore
import MyCoderStorage
package enum MessageContentSegment: Identifiable {
    case part(MessagePartContent)
    /// Consecutive thinking blocks of one agent iteration (or the same
    /// iteration split by the provider). They are merged into ONE spoiler,
    /// because they belong to the same thought. A thinking block that follows
    /// a tool call is a NEW thought and gets its own spoiler, so the chat keeps
    /// the exact order: reasoning → tool → reasoning → tool → answer.
    /// `id` — порядковый номер группы в сообщении: стабилен при росте
    /// текста чанками стрима, иначе SwiftUI пересоздавал вью спойлера на
    /// каждом чанке и терял раскрытие (owner report 2026-12-06).
    case reasoning(id: String, blocks: [String])
    case toolCalls([ToolCallInspectorStep])
    case approval(PendingToolApproval)

    package var id: String {
        switch self {
        case .part(let part):
            return "part-\(part.id)"
        case .reasoning(let id, _):
            return id
        case .toolCalls(let calls):
            return "tools-\(calls.first?.id ?? "empty")"
        case .approval(let approval):
            return "approval-\(approval.id)"
        }
    }

    /// Рисует ли часть хоть что-то. Пустой текст и step-маркеры не рисуют
    /// ничего, поэтому не имеют права разрывать группу вызовов.
    /// - Input: `part` — MessagePartContent
    /// - Output: Bool
    /// - What: Рисует ли часть хоть что-то. Пустой текст и step-маркеры не рисуют ничего, поэтому не имеют права разрывать группу вызовов.
    /// - Dependencies: `MessagePartContent`, `MessageContentSanitizerLogic.sanitizedTextPart`
    private static func rendersNothing(_ part: MessagePartContent) -> Bool {
        switch part {
        case .stepStart, .stepFinish:
            return true
        case .text(let text):
            return MessageContentSanitizerLogic.sanitizedTextPart(text) == nil
        default:
            return false
        }
    }

    /// - Input: части сообщения, approvals, метаданные результатов.
    /// - Output: сегменты контента для отображения.
    /// - What: группирует вызовы и reasoning, вставляя текстовые сегменты.
    /// - Dependencies: `MessagePartContent`, `PendingToolApproval`, `ToolResultMeta`, `flushCalls`, `flushReasoning`.
    package static func build(
        from parts: [MessagePartContent],
        approvals: [PendingToolApproval] = [],
        toolResultMeta: [String: ToolResultMeta] = [:]
    ) -> [MessageContentSegment] {
        // Страховка на источнике: любой текст, который попадёт в сегмент,
        // уже не содержит служебных токенов протокола вызова (owner report
        // 2026-12-03). Дублет санитайзинга дешевле утечки в пузырь.
        // Если у сообщения есть исполненные tool-вызовы, сырые fence-блоки
        // вызовов в тексте — дубли уже показанных спойлеров: visibleText их
        // убирает. Без tool-частей fence остаётся видимым (стрим/ошибка).
        let hasToolCalls = parts.contains { part in
            if case .toolCall = part { return true }
            return false
        }
        let cleanedParts = parts.map { part -> MessagePartContent in
            if case .text(let text) = part,
               ToolProtocolStripping.containsSpecialTokenProtocol(text) {
                return .text(ToolProtocolStripping.removeSpecialTokenBlocks(text))
            }
            if hasToolCalls, case .text(let text) = part {
                return .text(ToolProtocolStripping.visibleText(from: text))
            }
            if case .reasoning(let text) = part {
                return .reasoning(SmartEscapeLogic.decodeOutsideFences(text))
            }
            return part
        }
        var segments: [MessageContentSegment] = []
        var calls: [ToolCallInspectorStep] = []
        var reasoning: [String] = []
        var remainingApprovals = approvals
        var reasoningGroupOrdinal = 0

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет накопленные toolCalls сегментом и очищает буфер.
        /// - Dependencies: `calls`, `segments`.
        func flushCalls() {
            guard !calls.isEmpty else { return }
            segments.append(.toolCalls(calls))
            calls = []
        }

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет группу reasoning с порядковым id и очищает буфер.
        /// - Dependencies: `reasoning`, `reasoningGroupOrdinal`, `segments`.
        func flushReasoning() {
            guard !reasoning.isEmpty else { return }
            segments.append(.reasoning(id: "reasoning-\(reasoningGroupOrdinal)", blocks: reasoning))
            reasoningGroupOrdinal += 1
            reasoning = []
        }

        for (partIndex, part) in cleanedParts.enumerated() {
            if case .routeInfo = part {
                // Route chips render in the header, not in the content flow.
                continue
            }
            if case .reasoning(let text) = part {
                flushCalls()
                if !text.isEmpty { reasoning.append(text) }
                continue
            }
            if case .toolCall(let name, let args, let result, let callID) = part {
                flushReasoning()
                // При lite-загрузке истории результат ещё не прочитан:
                // флаг hasStoredResult говорит, что он существует в
                // хранилище, и спойлер подгрузит его лениво.
                let storedMeta = callID.flatMap { toolResultMeta[$0] }
                // Без callID id шага — позиция части в сообщении: хэш
                // аргументов менялся на каждом чанке стрима и пересоздавал
                // спойлер тула (owner report 2026-12-06).
                let stepID = (callID.flatMap { $0.isEmpty ? nil : $0 } != nil)
                    ? part.id
                    : "tool-part-\(partIndex)"
                let step = ToolCallInspectorStep(
                    id: stepID,
                    name: name,
                    args: args,
                    result: result,
                    callID: callID,
                    hasStoredResult: storedMeta?.hasStoredResult ?? false
                )
                if BackgroundCommandLogic.isCompletionToolName(name) {
                    // Пассивный отчёт фоновой задачи — отдельный закрытый
                    // спойлер, а не продолжение активной группы (owner
                    // directive 2026-12-12): иначе его вывод раскрывался
                    // вместе с ещё выполняющимся тулом.
                    flushCalls()
                    segments.append(.toolCalls([step]))
                } else if let callID,
                   let approvalIndex = remainingApprovals.firstIndex(where: { $0.callID == callID }) {
                    // Keep the card directly after its own call instead of
                    // after the whole grouped tool spoiler.
                    flushCalls()
                    segments.append(.toolCalls([step]))
                    segments.append(.approval(remainingApprovals.remove(at: approvalIndex)))
                } else {
                    calls.append(step)
                }
            } else if rendersNothing(part) {
                // Часть, которая не рисует ничего: пустой текст (round-trip
                // через БД оставляет такие между вызовами) и step-маркеры.
                // Раньше она разрывала группу вызовов, и после перезагрузки
                // чата тулы, слитые в один спойлер во время стриминга,
                // показывались отдельными панелями (owner report 2026-12-03).
                continue
            } else {
                flushReasoning()
                flushCalls()
                segments.append(.part(part))
            }
        }
        flushReasoning()
        flushCalls()
        for approval in remainingApprovals {
            segments.append(.approval(approval))
        }
        return segments
    }
}

/// Compact metadata chips shown above an assistant message produced through a
/// web provider (provider · model · effort · remote chat). Kept out of the
/// message content — the copy button copies only the model's answer.
