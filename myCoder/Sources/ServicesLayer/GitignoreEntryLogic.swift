import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure decision logic for whether a project's `.gitignore` needs a
/// `.mycoder/` entry. Deliberately **never applied automatically** — per
/// project policy, writing into a user's `.gitignore` requires their
/// explicit consent, so callers must invoke `appendingEntry` only in
/// response to an explicit user action (e.g. a "Add to .gitignore" button),
/// never during migration or database creation.
/// Legacy `.mycoder/` entries are recognized as covering (migration must not
/// duplicate the line), but newly appended entries always use `.mycoder/`.
package enum GitignoreEntryLogic {
    package static let mimocodeEntry = ".mycoder/"

    package static let legacyEntry = ".mycoder/"

    private static let recognizedVariants: Set<String> = [
        ".mycoder", ".mycoder/", "/.mycoder", "/.mycoder/",
        ".mycoder", ".mycoder/", "/.mycoder", "/.mycoder/",
    ]

    /// - Input: `existingContents` — текущий .gitignore или nil.
    /// - Output: true, если записи ещё нет.
    /// - What: ищет любой из `recognizedVariants` среди строк; nil-файл требует записи.
    /// - Dependencies: `recognizedVariants`.
    package static func needsEntry(existingContents: String?) -> Bool {
        guard let existingContents else { return true }
        let alreadyPresent = existingContents
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .contains { recognizedVariants.contains($0) }
        return !alreadyPresent
    }

    /// Returns `existingContents` with a `.mycoder/` line appended if it
    /// isn't already covered, or unchanged if it's already present.
    /// - Input: `existingContents` — String?
    /// - Output: String
    /// - What: Returns `existingContents` with a `.mycoder/` line appended if it isn't already covered, or unchanged if it's already present.
    /// - Dependencies: нет
    package static func appendingEntry(to existingContents: String?) -> String {
        guard needsEntry(existingContents: existingContents) else { return existingContents ?? "" }
        var content = existingContents ?? ""
        if !content.isEmpty && !content.hasSuffix("\n") {
            content += "\n"
        }
        content += "\(mimocodeEntry)\n"
        return content
    }
}
