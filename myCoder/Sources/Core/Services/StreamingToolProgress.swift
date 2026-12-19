import Foundation

/// Прогресс одного ответа. Нативные вызовы в разных слотах SSE не делят
/// ни таймер, ни порог очередного сообщения в консоль.
package struct StreamingToolProgress: Sendable {
    package private(set) var cards: [StreamingToolCard] = []
    private var starts: [Int: Date] = [:]
    private var completedBlocks = 0
    private var previous: [Int: StreamingToolCard] = [:]

    package init() {}

    /// - Input: готовые карточки транспорта текущего шага.
    /// - Output: обновлённое представление без аргументов вызова.
    /// - What: позволяет сообщению хранить только отображаемую часть состояния.
    /// - Dependencies: StreamingToolCard.
    package init(displaying cards: [StreamingToolCard]) {
        self.cards = cards
    }

    /// - Input: накопленный текст, нативные вызовы по индексам, обрыв и часы.
    /// - Output: строки для консоли, карточки доступны в cards.
    /// - What: обновляет все активные вызовы и сбрасывает закрытые слоты.
    /// - Dependencies: StreamingToolCallCardLogic.
    package mutating func update(text: String, calls: [NativeToolCall] = [],
                                 cut: Bool = false, now: Date = Date()) -> [String] {
        var next: [Int: StreamingToolCard] = [:]
        var lines: [String] = []
        // The final transport drops sparse slots without a name. Once a
        // named native call arrives, a text fence is no longer a tool call.
        let hasNativeCall = calls.contains(where: \.isComplete)
        let blocks = hasNativeCall ? [] : StreamingToolCallCardLogic.toolFences(in: text)
        // У нативных вызовов индексы неотрицательные. Отрицательные
        // номера различают соседние текстовые записи даже в одном чанке.
        let closed = blocks.count - (blocks.last?.closed == false ? 1 : 0)
        let lastKey = -blocks.count
        var closedCard = blocks.last?.closed == true ? previous[lastKey] : nil
        for (offset, block) in blocks.enumerated() {
            let key = -offset - 1
            let truncated = cut && offset == blocks.count - 1
            guard offset >= completedBlocks || !block.closed || truncated,
                  let card = StreamingToolCallCardLogic.card(
                    block: text[block.range], startedAt: starts[key], now: now,
                    truncatedByLimit: truncated) else { continue }
            if block.closed && !truncated {
                lines += Self.consoleLines(previous: previous[key], card: card)
                if key == lastKey { closedCard = card }
            } else {
                next[key] = card
            }
        }
        completedBlocks = closed
        for (index, call) in calls.enumerated() where call.isComplete {
            next[index] = StreamingToolCallCardLogic.card(
                name: call.name, arguments: call.arguments, startedAt: starts[index],
                now: now, truncatedByLimit: cut)
        }
        cards.removeAll(keepingCapacity: true)
        for key in next.keys.sorted() {
            guard let card = next[key] else { continue }
            starts[key] = starts[key] ?? now
            lines += Self.consoleLines(previous: previous[key], card: card)
            cards.append(card)
        }
        // finish_reason иногда приходит позже закрывающего разделителя.
        // Не показываем закрытый блок, но помним его размер до следующего.
        if let closedCard, next[lastKey] == nil {
            starts[lastKey] = starts[lastKey] ?? now
            next[lastKey] = closedCard
        }
        starts = starts.filter { next[$0.key] != nil }
        previous = next
        return lines
    }

    /// - Input: предыдущий и текущий срезы одного вызова.
    /// - Output: отметка каждых 4 КиБ и сообщение об обрыве без тела файла.
    /// - What: учитывает несколько пройденных порогов между обновлениями UI.
    /// - Dependencies: StreamingToolCard.
    private static func consoleLines(previous: StreamingToolCard?, card: StreamingToolCard) -> [String] {
        let before = (previous?.bytes ?? 0) / 4096
        let current = card.bytes / 4096
        var lines: [String] = []
        if current > before {
            for bucket in (before + 1)...current {
                lines.append("streaming \(card.toolName): \(bucket * 4).0 KB")
            }
        }
        if card.truncatedByLimit && previous?.truncatedByLimit != true {
            lines.append("streaming \(card.toolName): \(card.sizeText) · " + L.t("cut by the output limit"))
        }
        return lines
    }
}
