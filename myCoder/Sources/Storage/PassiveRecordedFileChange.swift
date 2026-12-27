import CryptoKit
import Foundation
import MyCoderCore

/// The observed byte transition of a successful local tool write. Git object IDs
/// are compared as opaque file identities, never used to identify the author.
package struct PassiveRecordedFileChange: Equatable, Sendable {
    private static let absent = String(repeating: "0", count: 40)
    package let before: String
    package let after: String
    package var isCreation: Bool { before == Self.absent }

    package init?(before: String?, after: String?) {
        guard let before, let after, Self.isObjectID(before), Self.isObjectID(after),
              before != after, after != Self.absent else { return nil }
        self.before = before
        self.after = after
    }

    /// - Input: text from bounded journal metadata or local Git plumbing.
    /// - Output: whether it has the full format of a SHA-1 Git object ID.
    /// - What: reject abbreviations, separators, non-ASCII and malformed IDs.
    /// - Dependencies: UTF-8.
    package static func isObjectID(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// - Input: bytes already captured by undo, nil for an absent file.
    /// - Output: unfiltered Git blob ID, or the all-zero absent marker.
    /// - What: compute the same identity as Git without running any command or reading another path.
    /// - Dependencies: CryptoKit's Git-compatible SHA-1 and Foundation.
    static func blobID(_ bytes: Data?) -> String {
        guard let bytes else { return absent }
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(bytes.count)\0".utf8))
        hash.update(data: bytes)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// - Input: optional message association and before/after of a successful tool write.
    /// - Output: compact undo metadata, without paths or message/file contents.
    /// - What: preserve the previous message mapping for rollback. No-op writes cannot prove a change.
    /// - Dependencies: JSONSerialization, AppLog.
    static func metadata(messageID: String?, before: String?, writtenUTF8: String?) -> String? {
        var fields: [String: String] = [:]
        if let messageID, !messageID.isEmpty { fields["messageId"] = messageID }
        if let before, let writtenUTF8,
           let change = Self(before: before, after: blobID(Data(writtenUTF8.utf8))) {
            fields["beforeBlob"] = change.before
            fields["afterBlob"] = change.after
        }
        guard !fields.isEmpty, let data = AppLog.attempt("Encode undo entry metadata", {
            try JSONSerialization.data(withJSONObject: fields)
        }) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension PassiveRecordedFileJournal.Row {
    package enum FileCategory: Equatable, Sendable { case source, test, documentation, other }

    /// Only a classification of the recorded path. It does not inspect file contents.
    package var fileCategory: FileCategory {
        let parts = displayPath.lowercased().split(separator: "/")
        guard let name = parts.last else { return .other }
        let ext = name.split(separator: ".").last ?? ""
        if ["md", "mdx", "rst", "adoc"].contains(ext)
            || parts.dropLast().contains(where: { ["docs", "doc", "documentation"].contains($0) }) {
            return .documentation
        }
        let stem = name.split(separator: ".").dropLast().joined(separator: ".")
        if parts.dropLast().contains(where: { ["test", "tests", "__tests__"].contains($0) || $0.hasSuffix("codertests") })
            || name.hasPrefix("test_") || ["tests", "_test", ".test", ".spec"].contains(where: { stem.hasSuffix($0) }) {
            return .test
        }
        let sourceExtensions = ["swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "java", "kt", "go",
                                "js", "ts", "jsx", "tsx", "py", "rs", "cs", "dart", "php", "html", "css", "vue"]
        return sourceExtensions.contains(String(ext)) ? .source : .other
    }
}
