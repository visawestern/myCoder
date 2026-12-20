import Foundation

import MyCoderCore

/// Turns a cut file-write card into a compact note in this turn's existing timeline.
package enum DirectWriteInterruptionDisplay {
    /// - Input: current cards, this turn's timeline and most recent transport notice.
    /// - Output: live cards and an optional sanitized console entry.
    /// - What: the transport emits toolProgress and then the same cut as a
    ///   notice. Remember its exact key while publishing the safe summary once.
    /// - Dependencies: retainNotes, interruptionNote, StreamingToolProgress.publish.
    package static func progress(
        _ cards: [StreamingToolCard], in timeline: inout [MessagePartContent], lastNotice: inout String?
    ) -> (live: [StreamingToolCard], console: String?) {
        let live = retainNotes(from: cards, in: &timeline)
        guard live.count < cards.count else { return (live, nil) }
        let cuts = cards.filter(\.truncatedByLimit)
        let key = cuts.map(\.truncatedHeadline).joined(separator: "\n")
        guard key != lastNotice else { return (live, nil) }
        // A single transport notice can cover mixed calls. Preserve any
        // non-write warnings when consuming the combined notice.
        let other = live.filter(\.truncatedByLimit).map(\.truncatedHeadline).joined(separator: "\n")
        if !other.isEmpty { _ = retainNotice(other, in: &timeline, lastNotice: &lastNotice) }
        lastNotice = key
        return (live, cuts.map { interruptionNote($0) ?? $0.truncatedHeadline }.joined(separator: "\n"))
    }

    /// - Input: a transport notice, timeline and previous notice of this turn.
    /// - Output: whether to publish the new status and console entry.
    /// - What: collapse repeated notices without replacing permanent file-cut notes.
    /// - Dependencies: MessagePartContent.
    package static func retainNotice(
        _ text: String, in timeline: inout [MessagePartContent], lastNotice: inout String?
    ) -> Bool {
        guard lastNotice != text else { return false }
        lastNotice = text
        let note = MessagePartContent.orchestratorNote("ℹ️ \(text)")
        if let index = timeline.lastIndex(where: { part in
            if case .orchestratorNote(let existing) = part { return existing.hasPrefix("ℹ️") }
            return false
        }) {
            timeline[index] = note
        } else {
            timeline.append(note)
        }
        return true
    }

    /// - Input: display cards for a Direct event and that assistant turn's timeline.
    /// - Output: the cards that should remain transient.
    /// - What: retains a cut write once, with only filename, size, tool and reason.
    /// - Dependencies: StreamingToolCard, MessagePartContent, interruptionNote.
    package static func retainNotes(
        from cards: [StreamingToolCard], in timeline: inout [MessagePartContent]
    ) -> [StreamingToolCard] {
        cards.filter { card in
            guard let note = interruptionNote(card) else { return true }
            let alreadyShown = timeline.contains { part in
                if case .orchestratorNote(let existing) = part { return existing == note }
                return false
            }
            if !alreadyShown { timeline.append(.orchestratorNote(note)) }
            return false
        }
    }

    /// - Input: a streamed display card, not its provider payload.
    /// - Output: a single-line summary or nil for an ordinary or non-file call.
    /// - What: retains neither the preview nor the file's parent directories.
    /// - Dependencies: filename, StreamingToolCard.sizeText, L.t.
    private static func interruptionNote(_ card: StreamingToolCard) -> String? {
        guard card.truncatedByLimit, ["write_file", "append_file", "edit_file"].contains(card.toolName)
        else { return nil }
        let parts = ["🔧 " + card.toolName, filename(card.target), card.sizeText, L.t("cut by the output limit")]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// - Input: optional target already shown on the live card.
    /// - Output: a bounded, one-line filename without directory or token details.
    /// - What: retains only the final path component, redacted before shortening.
    /// - Dependencies: SecretRedactor, CharacterSet.
    private static func filename(_ target: String?) -> String? {
        guard let target,
              let leaf = target.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
        else { return nil }
        let redacted = SecretRedactor.redact(String(leaf))
        let line = redacted.unicodeScalars.prefix(120).map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
                ? " " : String(scalar)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty || line == "." || line == ".." ? nil : line
    }
}
