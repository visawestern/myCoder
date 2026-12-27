import Foundation
import CryptoKit

/// Limits shared by the offline catalog writer and bounded passive readers.
package enum VersionedSkillCatalogLimits {
    package static let identityBytes = 1_024
    package static let sourceBytes = 2_048
    package static let nameBytes = 512
    package static let summaryBytes = 4_096
    package static let tagStackBytes = 4_096
    package static let requirementsBytes = 8_192
    package static let licenseNoticeBytes = 8_192
    package static let bodyBytes = 262_144
    package static let maxMetadataItems = 64
    package static let metadataItemBytes = 256
    package static let maxSearchTerms = 8
    package static let maxSearchTermBytes = 64
    package static let maxSearchResults = 32
    package static let maxHistoryResults = 32
}

/// Strict, byte-preserving validation of inert catalog metadata. A valid
/// source label, edition or digest does not certify license or runtime facts.
package enum VersionedSkillCatalogIdentity {
    /// - Input: a literal identifier supplied by an offline reviewed manifest.
    /// - Output: true if its exact UTF-8 bytes are bounded and unambiguous.
    /// - What: reject padding and control-bearing identifiers without normalization.
    /// - Dependencies: Foundation character categories.
    package static func validIdentifier(_ value: String, maxBytes: Int = VersionedSkillCatalogLimits.identityBytes) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.elementsEqual(value.utf8) && value.utf8.count <= maxBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// - Input: inert descriptive text and a byte ceiling.
    /// - Output: whether the field is bounded plain UTF-8.
    /// - What: allow descriptive tabs/newlines, never embedded NUL or other controls.
    /// - Dependencies: Foundation character categories.
    package static func validText(_ value: String, maxBytes: Int, allowEmpty: Bool = false) -> Bool {
        guard value.utf8.count <= maxBytes,
              allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) && ![9, 10, 13].contains($0.value)
        }
    }

    /// - Input: an explicitly supplied observed/imported UTC instant.
    /// - Output: whether it is finite and representable.
    /// - What: never synthesize a missing timestamp.
    /// - Dependencies: Date.
    package static func validTimestamp(_ date: Date) -> Bool {
        (-62_135_596_800.0...253_402_300_799.0).contains(date.timeIntervalSince1970)
    }

    /// - Input: stored SHA-256 label.
    /// - Output: true for exactly 64 lowercase ASCII hex bytes.
    /// - What: no Unicode normalization or guessed fingerprint.
    /// - Dependencies: UTF-8.
    package static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// - Input: already provided local document bytes.
    /// - Output: their exact SHA-256 label.
    /// - What: hashes bytes without altering line endings or Unicode.
    /// - Dependencies: CryptoKit.
    package static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// - Input: local Markdown bytes (not executable actions).
    /// - Output: true for a bounded, nonempty, exactly decodable body.
    /// - What: never reads or executes a referenced file.
    /// - Dependencies: Foundation Data and UTF-8.
    package static func validBody(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= VersionedSkillCatalogLimits.bodyBytes,
              let text = String(data: data, encoding: .utf8), Data(text.utf8) == data else { return false }
        return validText(text, maxBytes: VersionedSkillCatalogLimits.bodyBytes)
    }

    /// - Input: declared task tags, stack or requirements, in their provided order.
    /// - Output: canonical bounded JSON string array, or nil.
    /// - What: reject duplicate literal entries and preserve distinct Unicode bytes.
    /// - Dependencies: JSONEncoder and exact UTF-8 identity.
    package static func encodedMetadata(_ values: [String], maxBytes: Int) -> String? {
        guard values.count <= VersionedSkillCatalogLimits.maxMetadataItems,
              values.allSatisfy({ validIdentifier($0, maxBytes: VersionedSkillCatalogLimits.metadataItemBytes) }),
              Set(values.map { Data($0.utf8) }).count == values.count else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        do {
            let data = try encoder.encode(values)
            guard data.count <= maxBytes else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// - Input: an exact stored metadata array and the same field ceiling.
    /// - Output: decoded values only if the stored bytes are canonical and bounded.
    /// - What: damaged or arbitrary JSON is never reinterpreted as declared tags.
    /// - Dependencies: JSONDecoder and encodedMetadata.
    package static func decodedMetadata(_ value: String, maxBytes: Int) -> [String]? {
        guard value.utf8.count <= maxBytes else { return nil }
        do {
            let decoded = try JSONDecoder().decode([String].self, from: Data(value.utf8))
            guard let encoded = encodedMetadata(decoded, maxBytes: maxBytes),
                  encoded.utf8.elementsEqual(value.utf8) else { return nil }
            return decoded
        } catch {
            return nil
        }
    }
}
