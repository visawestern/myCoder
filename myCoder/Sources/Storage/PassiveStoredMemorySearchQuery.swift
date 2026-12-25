import Foundation

/// Explicit local literal search of already stored memory, not active retrieval.
package struct PassiveStoredMemorySearchQuery: Equatable, Sendable {
    package let literal: String

    /// - Input: user's exact nonblank literal text.
    /// - Output: a bounded printable search value or nil.
    /// - What: does not trim, normalize, tokenize, interpret wildcards or generate a query.
    /// - Dependencies: UTF-8 and control character validation.
    package init?(literal: String) {
        guard literal.utf8.prefix(257).count <= 256,
              !literal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !literal.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.literal = literal
    }

    /// - Input: two explicit literal search values.
    /// - Output: true only for identical UTF-8 bytes.
    /// - What: Unicode aliases and whitespace changes remain distinct visits.
    /// - Dependencies: String.UTF8View.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.literal.utf8.elementsEqual(rhs.literal.utf8)
    }

    /// - Input: strictly decoded, already redacted stored text.
    /// - Output: an inert bounded excerpt containing the literal, or nil.
    /// - What: rejects hidden/removed matches, keeps the displayed match even beyond
    ///   the default 512-character prefix, and never returns raw secret content.
    /// - Dependencies: literal range and bounded character slices.
    func excerpt(in text: String) -> (String, Bool)? {
        guard let match = text.range(of: literal, options: .literal),
              text[match].utf8.elementsEqual(literal.utf8) else { return nil }
        if text.count <= 512 { return (text, false) }
        let before = text[..<match.lowerBound]
        let after = text[match.upperBound...]
        let head = before.suffix(120)
        let middle = text[match]
        let tail = after.prefix(max(0, 510 - head.count - middle.count))
        let cutBefore = head.startIndex != before.startIndex
        let cutAfter = tail.endIndex != after.endIndex
        let excerpt = (cutBefore ? "…" : "") + String(head) + String(middle) + String(tail) + (cutAfter ? "…" : "")
        return (excerpt, cutBefore || cutAfter)
    }
}
