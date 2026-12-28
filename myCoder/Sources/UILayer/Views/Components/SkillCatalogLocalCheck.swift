import Foundation
import CryptoKit

/// Dated observations about shipped examples. They grant no stack support or tool permissions.
package struct SkillCatalogLocalCheck: Decodable, Equatable, Sendable {
    let id: String
    let version: String
    let source: String
    let dateUTC: String
    let reviewer: String
    let environment: String
    let scope: String
    let result: String
    let evidence: String
    let exampleSHA256: String
    let sourceSHA256: String?

    private struct Checks: Decodable {
        let catalogSHA256: String
        let checks: [SkillCatalogLocalCheck]
    }

    /// - Input: the already resolved local catalogue URL and the exact bytes decoded.
    /// - Output: scoped observations, empty if either resource has changed.
    /// - What: confine the optional report to a pinned sibling resource.
    /// - Dependencies: Foundation, CryptoKit, JSONDecoder.
    static func read(beside file: URL, catalog: Data) -> [Self] {
        let url = file.deletingLastPathComponent().appendingPathComponent("skill_card_checks.json")
        do {
            guard url.isFileURL, url.resolvingSymlinksInPath() == url,
                  try url.resourceValues(forKeys: [.fileSizeKey]).fileSize  .map({ $0 <= 256_000 }) == true else { return [] }
            let data = try Data(contentsOf: url)
            guard digest(data) == "55ce183264c3ce74b99451a091c3d460de2c4ae57781dbde55c126bafb67f017" else { return [] }
            let record = try JSONDecoder().decode(Checks.self, from: data)
            return record.catalogSHA256 == digest(catalog) ? record.checks : []
        } catch {
            return []
        }
    }

    /// - Input: projected card with edition, declared origin and example.
    /// - Output: true for the same literal edition and reviewed content.
    /// - What: prevent an observation being transferred to another edition.
    /// - Dependencies: SkillCatalogReferenceCard, SHA256.
    func matches(_ card: SkillCatalogReferenceCard) -> Bool {
        guard let manual = card.guide, let declared = card.provenance.declaredSource,
              let label = card.provenance.version, id.utf8.elementsEqual(manual.guideID.utf8),
              version.utf8.elementsEqual(label.utf8), source.utf8.elementsEqual(declared.utf8),
              case .recorded(let fields) = manual.guideSections else { return false }
        return exampleSHA256 == Self.digest(Data(fields.example.utf8))
    }

    /// - Input: exact file or example bytes.
    /// - Output: lowercase hexadecimal SHA-256 digest.
    /// - What: compare with the reviewed catalogue manifest.
    /// - Dependencies: CryptoKit.
    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
