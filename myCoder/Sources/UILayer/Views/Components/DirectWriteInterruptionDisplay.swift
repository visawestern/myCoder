import Foundation

import MyCoderCore

/// Turns a cut file-write card into a compact note in this turn's existing timeline.
package enum DirectWriteInterruptionDisplay {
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
