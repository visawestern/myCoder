import Foundation
import SQLite

/// Only already supplied and reviewed data. No path resolution, download or execution.
package enum VersionedSkillImportContent: Sendable {
    case referenceOnly
    case reviewedBody(markdownUTF8: Data, expectedSHA256: String)
}

/// Head selection is separate from the fact of import. A retry never silently
/// reselects an old edition after a different head has been chosen.
package enum VersionedSkillImportHead: Sendable {
    case keep
    case ifAbsent
    /// For the reviewed built-in seed only: select a new edition of a guide created
    /// in this batch, never restore an existing guide's previously cleared head.
    case ifAbsentOnInsert
    case replace(expectedEditionID: Int64)
}

package struct VersionedSkillImportEdition: Sendable {
    package let guideID: String
    package let versionLabel: String
    package let sourceOrigin: String
    package let sourceLocator: String
    package let sourceRevision: String
    package let licenseID: String?
    package let licenseNotice: String?
    package let authorDeclared: String?
    package let name: String
    package let summary: String
    package let category: String
    package let tags: [String]
    package let stack: [String]?
    package let declaredRequirements: [String]?
    package let content: VersionedSkillImportContent
    package let head: VersionedSkillImportHead

    /// - Input: exact supplied provenance, metadata, optional reviewed body and explicit head choice.
    /// - Output: an inert proposal, not an installed skill or authorization token.
    /// - What: copies declarations; caller must already have reviewed and authorized storage.
    /// - Dependencies: none.
    package init(guideID: String, versionLabel: String, sourceOrigin: String, sourceLocator: String,
                 sourceRevision: String, licenseID: String?, licenseNotice: String?, authorDeclared: String? = nil,
                 name: String, summary: String, category: String, tags: [String], stack: [String]?,
                 declaredRequirements: [String]?, content: VersionedSkillImportContent, head: VersionedSkillImportHead = .keep) {
        self.guideID = guideID
        self.versionLabel = versionLabel
        self.sourceOrigin = sourceOrigin
        self.sourceLocator = sourceLocator
        self.sourceRevision = sourceRevision
        self.licenseID = licenseID
        self.licenseNotice = licenseNotice
        self.authorDeclared = authorDeclared
        self.name = name
        self.summary = summary
        self.category = category
        self.tags = tags
        self.stack = stack
        self.declaredRequirements = declaredRequirements
        self.content = content
        self.head = head
    }
}

package struct VersionedSkillImportReceipt: Equatable, Sendable {
    package enum Disposition: Equatable, Sendable { case inserted, alreadyPresent }
    package let editionID: Int64
    package let disposition: Disposition
    package let selectedAsCurrent: Bool
    package let headChanged: Bool
}

package enum VersionedSkillImportError: Error, Equatable {
    case invalidBatch
    case invalidEdition(index: Int)
    case staleGeneration
    case identityConflict
    case bodyConflict
    case headConflict
    case writeFailed
    case invalidVerification
}

/// Internal validated bindings for one immutable edition. Strings retain
/// exact UTF-8 bytes; absent author/requirements are not synthesized.
struct ValidatedSkillImportEdition {
    typealias Limits = VersionedSkillCatalogLimits
    typealias Identity = VersionedSkillCatalogIdentity
    let input: VersionedSkillImportEdition
    let tagsJSON: String
    let stackJSON: String?
    let requirementsJSON: String?
    let body: Data?
    let digest: String?

    /// - Input: caller-supplied proposal, before any SQLite write.
    /// - Output: bounded validated bindings or nil.
    /// - What: verifies expected body bytes, explicit source identity/license and metadata format.
    /// - Dependencies: shared schema limits/identity validation.
    init?(_ input: VersionedSkillImportEdition) {
        guard Self.validIdentity(input), Self.validLabels(input),
              let tags = Identity.encodedMetadata(input.tags, maxBytes: Limits.tagStackBytes) else { return nil }
        let stack: String?
        if let supplied = input.stack {
            guard let encoded = Identity.encodedMetadata(supplied, maxBytes: Limits.tagStackBytes) else { return nil }
            stack = encoded
        } else {
            stack = nil
        }
        let requirements: String?
        if let supplied = input.declaredRequirements {
            guard let encoded = Identity.encodedMetadata(supplied, maxBytes: Limits.requirementsBytes) else { return nil }
            requirements = encoded
        } else {
            requirements = nil
        }
        var body: Data?
        var digest: String?
        switch input.content {
        case .referenceOnly:
            break
        case .reviewedBody(let data, let expectedSHA256):
            guard Self.hasDeclaredBodyLicense(input), Identity.validBody(data),
                  Identity.validDigest(expectedSHA256), Identity.digest(data).utf8.elementsEqual(expectedSHA256.utf8)
            else { return nil }
            body = data
            digest = expectedSHA256
        }
        if case .replace(let expected) = input.head, expected <= 0 { return nil }
        self.input = input
        tagsJSON = tags
        stackJSON = stack
        requirementsJSON = requirements
        self.body = body
        self.digest = digest
    }

    /// - Input: literal supplied edition/source keys.
    /// - Output: whether valid bounded identity is declared.
    /// - What: never treat moving "latest/main/master/head/current/stable" labels as immutable revisions.
    /// - Dependencies: schema identity validator and input strings.
    private static func validIdentity(_ input: VersionedSkillImportEdition) -> Bool {
        [input.guideID, input.versionLabel, input.sourceRevision].allSatisfy { Identity.validIdentifier($0) }
            && validSourceLabel(input.sourceOrigin) && !input.sourceOrigin.contains("?") && !input.sourceOrigin.contains("#")
            && validSourceLabel(input.sourceLocator)
            && !["latest", "main", "master", "head", "current", "stable"].contains(input.sourceRevision.lowercased())
    }

    /// - Input: exact reviewed source origin or locator.
    /// - Output: valid inert symbolic label, or an absolute URL without credential/query/fragment components.
    /// - What: never retain credential-bearing network URLs or normalize source identity. A symbolic
    ///   local/bundle path may retain its literal record selector (not interpreted as a URL).
    /// - Dependencies: bounded identifiers and Foundation URLComponents.
    private static func validSourceLabel(_ value: String) -> Bool {
        guard Identity.validIdentifier(value, maxBytes: Limits.sourceBytes) else { return false }
        let prefix = value.lowercased()
        let urlSchemes = ["http:", "https:", "ftp:", "sftp:", "ssh:", "file:"]
        guard value.contains("://") || urlSchemes.contains(where: { prefix.hasPrefix($0) }) else { return true }
        guard let components = URLComponents(string: value), let scheme = components.scheme,
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil else { return false }
        if scheme.lowercased() == "file" { return !components.path.isEmpty }
        return components.host?.isEmpty == false
    }

    /// - Input: supplied factual metadata labels.
    /// - Output: bounded valid text, unknown author still nil.
    /// - What: retains declared license notice exactly, without claiming independent verification.
    /// - Dependencies: shared limits and text validation.
    private static func validLabels(_ input: VersionedSkillImportEdition) -> Bool {
        (input.licenseID.map { Identity.validIdentifier($0) } ?? true)
            && (input.licenseNotice.map { Identity.validText($0, maxBytes: Limits.licenseNoticeBytes) } ?? true)
            && Identity.validText(input.name, maxBytes: Limits.nameBytes)
            && Identity.validText(input.summary, maxBytes: Limits.summaryBytes)
            && Identity.validIdentifier(input.category, maxBytes: Limits.identityBytes)
            && (input.authorDeclared.map { Identity.validText($0, maxBytes: Limits.identityBytes) } ?? true)
    }

    /// - Input: body-bearing proposal and its supplied license declaration.
    /// - Output: true only when a nonempty non-unknown license and notice are recorded.
    /// - What: this is a structural check, not independent legal or author verification.
    /// - Dependencies: shared text validator and explicit reviewed-body proposal.
    private static func hasDeclaredBodyLicense(_ input: VersionedSkillImportEdition) -> Bool {
        guard let license = input.licenseID, let notice = input.licenseNotice else { return false }
        let placeholders = ["unknown", "noassertion", "none", "unlicensed", "n/a"]
        return !placeholders.contains(license.lowercased())
            && !placeholders.contains(notice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            && Identity.validText(notice, maxBytes: Limits.licenseNoticeBytes)
    }

    /// - Input: the validated immutable fields in edition column order.
    /// - Output: exact bound SQLite values (not SQL source).
    /// - What: preserves nil requirements/author/body digest without inventing facts.
    /// - Dependencies: validated metadata and exact input.
    var bindings: [Binding?] {
        [input.guideID, input.versionLabel, input.sourceOrigin, input.sourceLocator, input.sourceRevision,
         input.licenseID, input.licenseNotice, input.authorDeclared, input.name, input.summary, input.category,
         tagsJSON, stackJSON, requirementsJSON, digest]
    }
}
