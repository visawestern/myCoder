import Foundation
import MyCoderCore
import MyCoderStorage

/// A pure projection of supplied local search results and separately approved,
/// app-authored reference notes. It does not read SQLite, classify a task,
/// approve content, attach bytes to a request, dispatch, use tools or alter
/// the ordinary chat. The caller must independently establish each live gate.
package enum PointSkillRecommendationProjection {
    package static let maximumCandidates = 64
    package static let maximumRecommendations = 5
    package static let maximumReferenceNotes = VersionedSkillReferenceLimits.maximumSelectedNotes
    package static let maximumReferenceBytes = VersionedSkillReferenceLimits.maximumNoteBytes
    package static let maximumTotalReferenceBytes = VersionedSkillReferenceLimits.maximumSelectedBytes

    /// A supplied observation, not an authorization or an intent parser.
    package enum TaskScope: Equatable, Sendable { case reviewedBenignDevelopment, unknown, other }

    /// Temporary exact identity for the supplied observation only. The
    /// generation and visits are compared, not used to open data or grant a lease.
    package struct Owner: Equatable, Sendable {
        package let requestID: String
        package let userID: String
        package let assistantID: String
        package let scope: PassiveRecordedFileJournalScope
        package let mode: ContextMode
        package let observedAt: Date
        package let generation: DatabaseStartupReadReceipt
        package let sceneID: UUID
        package let selectionVisit: UUID
        package let feedVisit: UUID
        package let bridgeIdentity: ObjectIdentifier
        /// Actual scalar SQLite catalogue revision, separate from the UI visit.
        package let catalogRevision: Int64
        package let catalogPresentationRevision: UUID
        private let promptDigest: String

        /// - Input: already observed request and current identity values.
        /// - Output: a point-in-time comparison receipt or nil.
        /// - What: compares exact existing metadata; no saved row, actor or authority is inferred.
        /// - Dependencies: the existing snapshot and bound scope types.
        package init?(snapshot: PointRequestSnapshot, scope: PassiveRecordedFileJournalScope,
                      userID: String, prompt: String, observation: RecordedContextCollectionFact,
                      taskScope: TaskScope, generation: DatabaseStartupReadReceipt, sceneID: UUID,
                      selectionVisit: UUID, feedVisit: UUID, bridgeIdentity: ObjectIdentifier,
                      catalogRevision: Int64, catalogPresentationRevision: UUID) {
            guard taskScope == .reviewedBenignDevelopment, catalogRevision >= 0,
                  observation.enteredPointCollection, snapshot.mode != .normal,
                  ContextMode(rawValue: observation.modeRaw) == snapshot.mode,
                  observation.observedAt == snapshot.recordedAt,
                  PointSkillRecommendationProjection.validTime(observation.observedAt),
                  [scope.sessionID, userID, snapshot.requestID, snapshot.assistantID].allSatisfy({
                      PointSkillRecommendationProjection.safeField($0, maximum: 1_024)
                  }),
                  !userID.utf8.elementsEqual(snapshot.assistantID.utf8),
                  snapshot.belongs(to: scope.sessionID, projectRoot: scope.projectRoot,
                                   userID: userID, prompt: prompt) else { return nil }
            requestID = snapshot.requestID
            self.userID = userID
            assistantID = snapshot.assistantID
            self.scope = scope
            mode = snapshot.mode
            observedAt = observation.observedAt
            self.generation = generation
            self.sceneID = sceneID
            self.selectionVisit = selectionVisit
            self.feedVisit = feedVisit
            self.bridgeIdentity = bridgeIdentity
            self.catalogRevision = catalogRevision
            self.catalogPresentationRevision = catalogPresentationRevision
            promptDigest = PointRequestSnapshot.digest(prompt)
        }

        /// - Input: the exact current visible request text.
        /// - Output: true when the original captured request digest matches.
        /// - What: compare the supplied bytes; does not recover or classify historical text.
        /// - Dependencies: the existing point request digest.
        package func matchesPrompt(_ prompt: String) -> Bool {
            PointRequestSnapshot.digest(prompt).utf8.elementsEqual(promptDigest.utf8)
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8)
                && lhs.userID.utf8.elementsEqual(rhs.userID.utf8)
                && lhs.assistantID.utf8.elementsEqual(rhs.assistantID.utf8)
                && lhs.scope == rhs.scope && lhs.mode == rhs.mode && lhs.observedAt == rhs.observedAt
                && lhs.generation == rhs.generation && lhs.sceneID == rhs.sceneID
                && lhs.selectionVisit == rhs.selectionVisit && lhs.feedVisit == rhs.feedVisit
                && lhs.bridgeIdentity == rhs.bridgeIdentity && lhs.catalogRevision == rhs.catalogRevision
                && lhs.catalogPresentationRevision == rhs.catalogPresentationRevision
                && lhs.promptDigest == rhs.promptDigest
        }
    }

    /// Byte-exact metadata identity, including the originally supplied source.
    /// An invalid or bodyless edition has no identity for automatic reference selection.
    package struct Edition: Hashable, Sendable {
        private let guideBytes: Data
        private let versionBytes: Data
        private let originBytes: Data
        private let locatorBytes: Data
        private let revisionBytes: Data
        package let editionID: Int64
        package let bodySHA256: String
        package var guideID: String { String(decoding: guideBytes, as: UTF8.self) }
        package var versionLabel: String { String(decoding: versionBytes, as: UTF8.self) }
        package var sourceOrigin: String { String(decoding: originBytes, as: UTF8.self) }
        package var sourceLocator: String { String(decoding: locatorBytes, as: UTF8.self) }
        package var sourceRevision: String { String(decoding: revisionBytes, as: UTF8.self) }

        /// - Input: a supplied metadata hit from Storage; no body is read.
        /// - Output: exact edition identity, or nil for unknown/malformed identity.
        /// - What: retain source/version bytes, not the imported summary or instructions.
        /// - Dependencies: exact limits and canonical SHA-256 representation.
        package init?(hit: VersionedSkillSearchHit) {
            guard hit.editionID > 0,
                  let digest = hit.bodySHA256, PointSkillRecommendationProjection.validDigest(digest),
                  PointSkillRecommendationProjection.safeField(hit.guideID, maximum: VersionedSkillCatalogLimits.identityBytes),
                  PointSkillRecommendationProjection.safeField(hit.versionLabel, maximum: VersionedSkillCatalogLimits.identityBytes),
                  PointSkillRecommendationProjection.safeSourceOrigin(hit.sourceOrigin),
                  PointSkillRecommendationProjection.safeSourceLocator(hit.sourceLocator),
                  PointSkillRecommendationProjection.safeField(hit.sourceRevision, maximum: VersionedSkillCatalogLimits.identityBytes) else { return nil }
            guideBytes = Data(hit.guideID.utf8)
            versionBytes = Data(hit.versionLabel.utf8)
            originBytes = Data(hit.sourceOrigin.utf8)
            locatorBytes = Data(hit.sourceLocator.utf8)
            revisionBytes = Data(hit.sourceRevision.utf8)
            editionID = hit.editionID
            bodySHA256 = digest
        }
    }

    /// Explicit observations supplied by the caller; no compatibility is inferred
    /// from a source name, a tool's existence, an imported tag or a search score.
    package enum Compatibility: Equatable, Sendable { case matched, unknown, incompatible }
    package enum Reason: Equatable, Sendable { case taskAndStack, task, declaredStack }

    package struct Candidate: Sendable {
        package let hit: VersionedSkillSearchHit
        package let position: Int
        package let compatibility: Compatibility
        package let reason: Reason

        package init(hit: VersionedSkillSearchHit, position: Int,
                     compatibility: Compatibility, reason: Reason) {
            self.hit = hit
            self.position = position
            self.compatibility = compatibility
            self.reason = reason
        }
    }

    /// Bound metadata from an already completed local query, not the query
    /// itself. No prompt or query text is retained here.
    package struct ScoredBatch: Sendable {
        package let owner: Owner
        package let searchGeneration: DatabaseStartupReadReceipt
        /// Read with the metadata inside the same SQLite read snapshot.
        package let searchCatalogRevision: Int64
        package let candidates: [Candidate]

        package init(owner: Owner, searchGeneration: DatabaseStartupReadReceipt,
                     searchCatalogRevision: Int64, candidates: [Candidate]) {
            self.owner = owner
            self.searchGeneration = searchGeneration
            self.searchCatalogRevision = searchCatalogRevision
            self.candidates = candidates
        }
    }

    /// A user's already observed exclusions for this exact request visit.
    package struct Exclusions: Sendable {
        package let owner: Owner
        package let editions: Set<Edition>

        package init(owner: Owner, editions: Set<Edition>) {
            self.owner = owner
            self.editions = editions
        }
    }

    package enum Disposition: Sendable, Equatable {
        case metadataOnly, locallySelected, excludedByUser, outdated, incompatible, unknownCompatibility
    }

    package struct Recommendation: Sendable {
        package let edition: Edition
        package let name: String?
        package let authorDeclared: String?
        package let licenseID: String?
        package let rank: Double
        package let reason: Reason
        package let disposition: Disposition
        /// Only the already separately approved short reference, never the imported body.
        package let referenceNote: VersionedSkillReferenceNoteRead?
    }

    package struct Result: Sendable {
        package let owner: Owner
        package let recommendations: [Recommendation]
        package let omittedCandidateCount: Int
        package let projectedReferenceBytes: Int
    }

    private struct Ranked {
        let candidate: Candidate
        let edition: Edition
        let rank: Double
    }

    /// - Input: same current request identity, supplied scored metadata, separately approved notes and exact exclusions.
    /// - Output: a bounded ordered passive shortlist, or nil on uncertain owner.
    /// - What: selects only already supplied short notes; never executes or asserts any note was attached or sent.
    /// - Dependencies: explicit limits, precise edition identity and caller-supplied score order.
    package static func project(captured: Owner, current: Owner?, scored: ScoredBatch,
                                reviewedNotes: [VersionedSkillReferenceNoteRead], exclusions: Exclusions? = nil) -> Result? {
        guard captured == current, scored.owner == captured, scored.searchGeneration == captured.generation,
              scored.searchCatalogRevision == captured.catalogRevision, exclusions.map({ $0.owner == captured }) ?? true, scored.candidates.count <= maximumCandidates,
              reviewedNotes.count <= maximumCandidates,
              (exclusions?.editions.count ?? 0) <= maximumCandidates else { return nil }
        let candidates = scored.candidates
        let excluded = exclusions?.editions ?? []
        let ranked = uniqueRanked(candidates)
        // A read receipt can only be produced by Storage in production.
        // Its exact source/edition, note head and revision are checked below.
        let notesByEdition = Dictionary(grouping: reviewedNotes, by: { $0.target.editionID ?? 0 })
        var recommendations: [Recommendation] = []
        var bytes = 0
        var selected = 0
        for item in ranked.prefix(maximumRecommendations) {
            let hit = item.candidate.hit
            let license = optionalSafeField(hit.licenseID, maximum: 128)
            let disposition: Disposition
            var reference: VersionedSkillReferenceNoteRead?
            if excluded.contains(item.edition) {
                disposition = .excludedByUser
            } else if !hit.isCurrent {
                disposition = .outdated
            } else if item.candidate.compatibility == .incompatible {
                disposition = .incompatible
            } else if item.candidate.compatibility == .unknown {
                disposition = .unknownCompatibility
            } else if let license, !["unknown","noassertion","none","unlicensed","n/a"].contains(license.lowercased()),
                      selected < maximumReferenceNotes,
                      let note = uniqueValidNote(notesByEdition[item.edition.editionID], edition: item.edition,
                                                 owner: captured),
                      bytes <= maximumTotalReferenceBytes - note.text.utf8.count {
                reference = note
                selected += 1
                bytes += note.text.utf8.count
                disposition = .locallySelected
            } else {
                disposition = .metadataOnly
            }
            recommendations.append(.init(edition: item.edition,
                name: optionalSafeField(hit.name, maximum: 256),
                authorDeclared: optionalSafeField(hit.authorDeclared, maximum: 256), licenseID: license,
                rank: item.rank, reason: item.candidate.reason, disposition: disposition, referenceNote: reference))
        }
        return .init(owner: captured, recommendations: recommendations,
                     omittedCandidateCount: candidates.count - recommendations.count, projectedReferenceBytes: bytes)
    }

    /// - Input: supplied candidates in arbitrary completion order.
    /// - Output: unique scored editions in the already established local search order.
    /// - What: reject ambiguous ordinal/edition identities; prefer the sole current edition per exact guide.
    /// - Dependencies: finite rank, unique ordinals and byte-exact guide identifiers.
    private static func uniqueRanked(_ candidates: [Candidate]) -> [Ranked] {
        let ordinals = Dictionary(grouping: candidates, by: \.position)
        let editions = Dictionary(grouping: candidates, by: { $0.hit.editionID })
        let byGuide = Dictionary(grouping: candidates, by: { Data($0.hit.guideID.utf8) })
        let eligible: [Ranked] = candidates.compactMap { candidate in
            let hit = candidate.hit
            guard (0..<maximumCandidates).contains(candidate.position),
                  ordinals[candidate.position]?.count == 1, editions[hit.editionID]?.count == 1,
                  let rank = hit.rank, rank.isFinite, let edition = Edition(hit: hit),
                  let group = byGuide[Data(hit.guideID.utf8)] else { return nil }
            let current = group.filter { $0.hit.isCurrent }
            // Contradictory current editions are never resolved by a ranking tie-breaker.
            guard current.count <= 1 else { return nil }
            if let only = current.first, only.hit.editionID != hit.editionID { return nil }
            return Ranked(candidate: candidate, edition: edition, rank: rank)
        }
        return eligible.sorted { $0.candidate.position < $1.candidate.position }.reduce(into: [Ranked]()) { result, item in
            // If only archived editions exist keep at most one as explicitly outdated metadata.
            guard !result.contains(where: { $0.edition.guideID.utf8.elementsEqual(item.edition.guideID.utf8) })
            else { return }
            result.append(item)
        }
    }

    /// - Input: actual stored current-note receipts for one exact selected edition.
    /// - Output: only a unique validated note from the identical current read revision.
    /// - What: never infer editor approval from a summary, raw body, rank or fabricated note.
    /// - Dependencies: Storage-issued receipt, exact edition identity and separate editorial validation.
    private static func uniqueValidNote(_ notes: [VersionedSkillReferenceNoteRead]?, edition: Edition,
                                        owner: Owner) -> VersionedSkillReferenceNoteRead? {
        guard let notes, notes.count == 1, let note = notes.first, note.noteID > 0,
              note.generation == owner.generation, note.catalogRevision == owner.catalogRevision,
              note.target.editionID == edition.editionID,
              note.target.guideID.utf8.elementsEqual(edition.guideID.utf8),
              note.target.versionLabel.utf8.elementsEqual(edition.versionLabel.utf8),
              note.target.sourceOrigin.utf8.elementsEqual(edition.sourceOrigin.utf8),
              note.target.sourceLocator.utf8.elementsEqual(edition.sourceLocator.utf8),
              note.target.sourceRevision.utf8.elementsEqual(edition.sourceRevision.utf8),
              note.target.bodySHA256.utf8.elementsEqual(edition.bodySHA256.utf8),
              VersionedSkillReferenceValidation.validEditorialSource(note.editorialSource),
              VersionedSkillReferenceValidation.validReviewer(note.reviewerDeclared),
              VersionedSkillCatalogIdentity.validTimestamp(note.reviewedAt),
              VersionedSkillReferenceValidation.validApprovedNoteText(note.text, expectedSHA256: note.noteSHA256)
        else { return nil }
        return note
    }

    /// - Input: already supplied local bytes.
    /// - Output: exact canonical hash, not an approval statement.
    /// - What: compare supplied identity bytes only.
    /// - Dependencies: the existing shared digest.
    package static func digest(_ text: String) -> String {
        VersionedSkillCatalogIdentity.digest(Data(text.utf8))
    }

    /// - Input: Candidate digest string.
    /// - Output: True only for the expected lower-case hexadecimal form.
    /// - What: Checks representation; does not authenticate the underlying data.
    /// - Dependencies: Bounded UTF-8 hexadecimal character checks.
    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// - Input: Claimed note review date.
    /// - Output: True only within the supported UTC timestamp interval.
    /// - What: Rejects invalid or unsupported times, without proving when review occurred.
    /// - Dependencies: Foundation Date and finite timestamp range.
    private static func validTime(_ date: Date) -> Bool {
        (-62_135_596_800.0...253_402_300_799.0).contains(date.timeIntervalSince1970)
    }

    /// Reject malformed or obviously sensitive display fields. The incoming
    /// field still has to be a separately validated catalogue value.
    /// - Input: Candidate catalogue display text and byte maximum.
    /// - Output: True only for bounded, unaltered, printable nonsecret text.
    /// - What: Rejects leading/trailing whitespace and redacted, illegal or control characters.
    /// - Dependencies: Foundation character sets and existing SecretRedactor.
    private static func safeField(_ text: String, maximum: Int) -> Bool {
        !text.isEmpty && text.utf8.count <= maximum
            && text.utf8.elementsEqual(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            && !text.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0)
            })
            && text.utf8.elementsEqual(SecretRedactor.redact(text).utf8)
    }

    /// - Input: Optional candidate display string and byte limit.
    /// - Output: Exact supplied string or nil.
    /// - What: Omitted or invalid optional text is not represented as known.
    /// - Dependencies: safeField and unchanged UTF-8 identity.
    private static func optionalSafeField(_ text: String?, maximum: Int) -> String? {
        guard let text, safeField(text, maximum: maximum) else { return nil }
        return text
    }

    /// A source value is kept exact or rejected, not normalized to another source.
    /// A descriptive namespace (for example github:owner/repository) is not a URL.
    /// - Input: Declared catalogue source origin.
    /// - Output: True for the supported source namespace or valid credential-free HTTP(S) form.
    /// - What: Validates the exact origin shape without navigation or source authentication.
    /// - Dependencies: safeField, catalogue source length limit and safeHTTPSource.
    private static func safeSourceOrigin(_ origin: String) -> Bool {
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

    /// Retain a repository-relative source locator or an HTTP(S) source
    /// without embedded credentials or query/fragment. Local record anchors
    /// remain valid; they are a named resource location, never navigated here.
    /// - Input: Declared catalogue source locator.
    /// - Output: True for the supported relative locator or valid credential-free HTTP(S) form.
    /// - What: Rejects disallowed paths, embedded credentials and malformed anchors.
    /// - Dependencies: safeField, URLComponents and safeHTTPSource.
    private static func safeSourceLocator(_ locator: String) -> Bool {
        guard safeField(locator, maximum: VersionedSkillCatalogLimits.sourceBytes), !locator.hasPrefix("/"),
              !locator.contains("@"), !locator.contains("?") else { return false }
        if locator.contains("://") { return safeHTTPSource(locator) }
        guard URLComponents(string: locator)?.scheme == nil, !locator.contains("\\") else { return false }
        if let anchor = locator.split(separator: "#", omittingEmptySubsequences: false).dropFirst().first {
            guard !anchor.isEmpty, locator.filter({ $0 == "#" }).count == 1 else { return false }
        }
        return true
    }

    /// - Input: Candidate absolute source URL.
    /// - Output: True only for parsed HTTP(S) host without credentials, query or fragment.
    /// - What: Checks URL structure without opening or retrieving the source.
    /// - Dependencies: Foundation URLComponents.
    private static func safeHTTPSource(_ value: String) -> Bool {
        guard let parsed = URLComponents(string: value), let scheme = parsed.scheme,
              ["http", "https"].contains(scheme.lowercased()), parsed.host != nil,
              parsed.user == nil, parsed.password == nil, parsed.query == nil,
              parsed.fragment == nil else { return false }
        return true
    }
}
