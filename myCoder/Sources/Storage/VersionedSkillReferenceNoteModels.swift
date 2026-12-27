import Foundation
import MyCoderCore

/// Separate editorial reference data, not skill installation or compatibility.
package enum VersionedSkillReferenceLimits {
    package static let maximumNoteBytes = 2_048
    package static let maximumSelectedNotes = 3
    package static let maximumSelectedBytes = 6_144
    package static let maximumImportBatch = 32
}

/// Exact immutable edition identity. An offline seed may leave the local
/// integer ID unknown until the existing edition is resolved in SQLite.
package struct VersionedSkillReferenceTarget: Equatable, Sendable {
    package let editionID: Int64?
    package let guideID: String
    package let versionLabel: String
    package let sourceOrigin: String
    package let sourceLocator: String
    package let sourceRevision: String
    package let bodySHA256: String

    package init(editionID: Int64? = nil, guideID: String, versionLabel: String,
                 sourceOrigin: String, sourceLocator: String, sourceRevision: String, bodySHA256: String) {
        self.editionID = editionID
        self.guideID = guideID
        self.versionLabel = versionLabel
        self.sourceOrigin = sourceOrigin
        self.sourceLocator = sourceLocator
        self.sourceRevision = sourceRevision
        self.bodySHA256 = bodySHA256
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.editionID == rhs.editionID && lhs.guideID.utf8.elementsEqual(rhs.guideID.utf8)
            && lhs.versionLabel.utf8.elementsEqual(rhs.versionLabel.utf8)
            && lhs.sourceOrigin.utf8.elementsEqual(rhs.sourceOrigin.utf8)
            && lhs.sourceLocator.utf8.elementsEqual(rhs.sourceLocator.utf8)
            && lhs.sourceRevision.utf8.elementsEqual(rhs.sourceRevision.utf8)
            && lhs.bodySHA256.utf8.elementsEqual(rhs.bodySHA256.utf8)
    }

    /// - Input: Resolved edition database identifier.
    /// - Output: Copy of the target preserving all other declared identity fields.
    /// - What: Substitutes the stored edition identifier without changing source or body digest.
    /// - Dependencies: VersionedSkillReferenceTarget value initializer.
    func resolved(editionID: Int64) -> Self {
        .init(editionID: editionID, guideID: guideID, versionLabel: versionLabel,
              sourceOrigin: sourceOrigin, sourceLocator: sourceLocator, sourceRevision: sourceRevision,
              bodySHA256: bodySHA256)
    }

    var isValid: Bool {
        let identity = VersionedSkillCatalogIdentity.self
        return (editionID.map { $0 > 0 } ?? true)
            && identity.validIdentifier(guideID) && identity.validIdentifier(versionLabel)
            && VersionedSkillReferenceValidation.safeSourceOrigin(sourceOrigin)
            && VersionedSkillReferenceValidation.safeSourceLocator(sourceLocator)
            && identity.validIdentifier(sourceRevision) && identity.validDigest(bodySHA256)
    }
}

/// Supplied separately editor-approved *own-authored* inert reference note.
/// The type does not authenticate the named reviewer, prove compatibility,
/// approve imported instructions, or authorize future execution.
package struct VersionedSkillReferenceNoteInput: Sendable {
    package enum Head: Equatable, Sendable {
        case keep
        /// Only a genuinely new note may fill an empty head on explicit import.
        /// Replaying a prior note cannot undo a later explicit withdrawal.
        case ifAbsent
    }

    package let target: VersionedSkillReferenceTarget
    package let editorialID: UUID
    package let editorialSource: String
    package let reviewerDeclared: String
    package let reviewedAt: Date
    package let text: String
    package let noteSHA256: String
    package let head: Head

    package init(target: VersionedSkillReferenceTarget, editorialID: UUID, editorialSource: String,
                 reviewerDeclared: String, reviewedAt: Date, text: String, noteSHA256: String,
                 head: Head = .keep) {
        self.target = target
        self.editorialID = editorialID
        self.editorialSource = editorialSource
        self.reviewerDeclared = reviewerDeclared
        self.reviewedAt = reviewedAt
        self.text = text
        self.noteSHA256 = noteSHA256
        self.head = head
    }

    var isValid: Bool {
        target.isValid && VersionedSkillReferenceValidation.validEditorialSource(editorialSource)
            && VersionedSkillReferenceValidation.validReviewer(reviewerDeclared)
            && VersionedSkillCatalogIdentity.validTimestamp(reviewedAt)
            && VersionedSkillReferenceValidation.validApprovedNoteText(text, expectedSHA256: noteSHA256)
    }
}

/// Immutable persisted note metadata, returned only in an explicit receipt.
package struct VersionedSkillReferenceNoteRead: Sendable {
    package let target: VersionedSkillReferenceTarget
    package let noteID: Int64
    package let editorialID: UUID
    package let editorialSource: String
    package let reviewerDeclared: String
    package let reviewedAt: Date
    package let text: String
    package let noteSHA256: String
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
}

package struct VersionedSkillReferenceNoteWriteReceipt: Equatable, Sendable {
    package enum Disposition: Equatable, Sendable { case inserted, alreadyPresent }
    package let target: VersionedSkillReferenceTarget
    package let noteID: Int64
    package let disposition: Disposition
    package let selectedAsCurrentReference: Bool
    package let referenceHeadChanged: Bool
}

package struct VersionedSkillReferenceBatchReceipt: Equatable, Sendable {
    package let notes: [VersionedSkillReferenceNoteWriteReceipt]
    package let catalogRevision: Int64
}

package enum VersionedSkillReferenceError: Error, Equatable {
    case invalidBatch
    case invalidNote(index: Int)
    case staleGeneration
    case staleCatalogRevision
    case editionUnavailable
    case bodyDigestMismatch
    case noteConflict
    case headConflict
    case writeFailed
}

/// Shared structural boundary. Approval comes from a separately reviewed
/// editorial input; a hash and these plain-text checks never establish it.
package enum VersionedSkillReferenceValidation {
    /// - Input: Candidate reference text and maximum byte count.
    /// - Output: True only if exact text satisfies existing identifier and redaction checks.
    /// - What: Rejects malformed, illegal or redaction-altered text; does not certify editorial approval.
    /// - Dependencies: VersionedSkillCatalogIdentity, Foundation character sets and SecretRedactor.
    private static func safeField(_ text: String, maximum: Int) -> Bool {
        VersionedSkillCatalogIdentity.validIdentifier(text, maxBytes: maximum)
            && !text.unicodeScalars.contains(where: { CharacterSet.illegalCharacters.contains($0) })
            && text.utf8.elementsEqual(SecretRedactor.redact(text).utf8)
    }

    /// - Input: Claimed editorial source string.
    /// - Output: True for a bounded supported source origin or locator.
    /// - What: Checks representation, not reviewer or source authenticity.
    /// - Dependencies: safeField, safeSourceOrigin and safeSourceLocator.
    package static func validEditorialSource(_ text: String) -> Bool {
        safeField(text, maximum: VersionedSkillCatalogLimits.sourceBytes)
            && (safeSourceOrigin(text) || safeSourceLocator(text))
    }

    /// - Input: Declared reviewer string.
    /// - Output: True for bounded exact structurally valid nonsecret text.
    /// - What: Checks display representation, not reviewer identity or approval.
    /// - Dependencies: safeField and catalogue identity byte limit.
    package static func validReviewer(_ text: String) -> Bool {
        safeField(text, maximum: VersionedSkillCatalogLimits.identityBytes)
    }

    /// - Input: independently reviewed own prose and its expected digest.
    /// - Output: true for bounded single-line data with exact bytes.
    /// - What: reject obvious command-shaped material; not a semantic trust classifier.
    /// - Dependencies: separate editorial input and byte-exact SHA-256.
    package static func validApprovedNoteText(_ text: String, expectedSHA256: String) -> Bool {
        guard safeField(text, maximum: VersionedSkillReferenceLimits.maximumNoteBytes),
              !text.contains(where: { "<>|\u{0060};".contains($0) }),
              !text.contains("://"), !text.contains("$("), !text.contains("&&"),
              VersionedSkillCatalogIdentity.validDigest(expectedSHA256) else { return false }
        let lower = text.lowercased()
        let commandPrefixes = ["run ", "execute ", "install ", "invoke ", "command ", "sudo ", "bash ", "sh ",
            "curl ", "ssh ", "git ", "python ", "powershell ", "cmd ", "запусти ", "выполни ", "установи ",
            "вызови ", "отправь "]
        guard !commandPrefixes.contains(where: { lower.hasPrefix($0) }) else { return false }
        return VersionedSkillCatalogIdentity.digest(Data(text.utf8)).utf8.elementsEqual(expectedSHA256.utf8)
    }

    /// An exact reviewed source namespace or credential-free HTTP(S) locator.
    /// - Input: Declared source origin.
    /// - Output: True for supported namespace or credential-free HTTP(S) origin.
    /// - What: Checks exact origin form without contacting or authenticating the source.
    /// - Dependencies: safeField, catalogue source limits and safeHTTPSource.
    static func safeSourceOrigin(_ origin: String) -> Bool {
        guard safeField(origin, maximum: VersionedSkillCatalogLimits.sourceBytes), !origin.hasPrefix("/"),
              !origin.contains("@"), !origin.contains("?"), !origin.contains("#") else { return false }
        if origin.contains("://") { return safeHTTPSource(origin) }
        let parts = origin.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1 { return !origin.contains("%") && !origin.contains("\\") }
        guard parts.count == 2, let namespace = parts.first, let name = parts.last,
              !namespace.isEmpty, !name.isEmpty,
              !["http", "https", "ftp", "file", "data", "mailto", "ssh"].contains(namespace.lowercased())
        else { return false }
        let letters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        return namespace.allSatisfy { letters.contains($0) }
            && name.allSatisfy { letters.contains($0) || $0 == "/" }
    }

    /// Repository-relative source paths may contain an exact local record anchor.
    /// - Input: Declared source locator.
    /// - Output: True for supported relative locator or credential-free HTTP(S) locator.
    /// - What: Checks shape and local record anchor without navigation.
    /// - Dependencies: safeField, URLComponents and safeHTTPSource.
    static func safeSourceLocator(_ locator: String) -> Bool {
        guard safeField(locator, maximum: VersionedSkillCatalogLimits.sourceBytes), !locator.hasPrefix("/"),
              !locator.contains("@"), !locator.contains("?") else { return false }
        if locator.contains("://") { return safeHTTPSource(locator) }
        guard URLComponents(string: locator)?.scheme == nil, !locator.contains("\\") else { return false }
        if let anchor = locator.split(separator: "#", omittingEmptySubsequences: false).dropFirst().first {
            guard !anchor.isEmpty, locator.filter({ $0 == "#" }).count == 1 else { return false }
        }
        return true
    }

    /// - Input: Candidate HTTP(S) source string.
    /// - Output: True for a parsed host without embedded credentials, query or fragment.
    /// - What: Validates URL structure; performs no network access.
    /// - Dependencies: Foundation URLComponents.
    private static func safeHTTPSource(_ value: String) -> Bool {
        guard let parsed = URLComponents(string: value), let scheme = parsed.scheme,
              ["http", "https"].contains(scheme.lowercased()), parsed.host != nil,
              parsed.user == nil, parsed.password == nil, parsed.query == nil,
              parsed.fragment == nil else { return false }
        return true
    }
}
