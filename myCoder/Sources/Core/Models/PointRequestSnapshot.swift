import Foundation
import CryptoKit

/// The identity of a single user-initiated request. A retry retains this
/// identity. Only compact references are kept here, never a second transcript.
package struct PointRequestSnapshot: Hashable, Codable, Sendable {
    package struct Material: Hashable, Codable, Sendable {
        package enum Status: String, Codable, Sendable {
            case unchanged, added, changed, missing
        }

        package let key: String
        package let label: String
        package let fingerprint: String
        package let status: Status

        package init(key: String, label: String, fingerprint: String, status: Status) {
            self.key = key
            self.label = label
            self.fingerprint = fingerprint
            self.status = status
        }
    }

    package struct Reference: Hashable, Codable, Sendable {
        package enum Kind: String, Codable, Sendable { case memory, goal }
        package let kind: Kind
        package let label: String
        package let source: String?
        package let date: Date?

        package init(kind: Kind, detail: String, source: String? = nil, date: Date? = nil) {
            self.kind = kind
            self.label = PointTaskEvent.excerpt(detail)
            self.source = source.map(PointTaskEvent.excerpt)
            self.date = date
        }
    }

    /// A request-time receipt. Only a separately approved, bounded editorial note
    /// may have text here. Imported guide bodies are never copied into a prompt.
    package struct Guide: Hashable, Codable, Sendable {
        package enum Status: String, Codable, Sendable { case included, excluded, metadata }
        package let id: String
        package let version: String
        package let title: String
        package let source: String
        package let revision: String
        package let status: Status
        package let note: String?
        package let noteSHA256: String?
        package let preparedTextSHA256: String?
        // Metadata-only recommendation provenance. Older snapshots omit these optional fields.
        package let editionSHA256: String?
        package let declaredStack: String?
        package let matchedTopics: [String]?

        package init(id: String, version: String, title: String, source: String, revision: String,
                     status: Status, note: String? = nil, noteSHA256: String? = nil, preparedTextSHA256: String? = nil,
                     editionSHA256: String? = nil, declaredStack: String? = nil, matchedTopics: [String]? = nil) {
            self.id = id
            self.version = version
            self.title = PointTaskEvent.excerpt(title)
            self.source = source
            self.revision = revision
            self.status = status
            self.note = status == .included ? note : nil
            self.noteSHA256 = status == .included ? noteSHA256 : nil
            self.preparedTextSHA256 = status == .included ? preparedTextSHA256 : nil
            self.editionSHA256 = editionSHA256
            self.declaredStack = status == .metadata ? declaredStack : nil
            self.matchedTopics = status == .metadata ? matchedTopics : nil
        }
    }

    package let guides: [Guide]?
    package let references: [Reference]?
    package let requestID: String
    package let userID: String
    package let assistantID: String
    package let mode: ContextMode
    package let recordedAt: Date
    package let materials: [Material]
    package let sources: [PointTaskEvent]
    package let omitted: Int
    private let scope: String
    private let promptDigest: String

    package init(requestID: String, userID: String, assistantID: String, mode: ContextMode, recordedAt: Date,
                 sessionID: String, projectRoot: String, prompt: String,
                 materials: [Material], sources: [PointTaskEvent], omitted: Int,
                 references: [Reference] = [], guides: [Guide] = []) {
        self.guides = guides.isEmpty ? nil : Array(guides.prefix(5))
        self.references = references.isEmpty ? nil : Array(references.prefix(6))
        self.requestID = requestID
        self.userID = userID
        self.assistantID = assistantID
        self.mode = mode
        self.recordedAt = recordedAt
        self.materials = Array(materials.prefix(96))
        self.sources = Array(sources.prefix(12))
        self.omitted = omitted + max(0, materials.count - 96)
        scope = Self.digest(projectRoot + "\0" + sessionID)
        promptDigest = Self.digest(prompt)
    }

    /// - Input: exact selection and saved user row.
    /// - Output: true only for this prompt in the original chat and project.
    /// - What: reused IDs, copied metadata and edits cannot rebind a snapshot.
    /// - Dependencies: UTF-8 identity, no database lookup.
    package func belongs(to sessionID: String, projectRoot: String, userID: String, prompt: String) -> Bool {
        mode != .normal && !sessionID.isEmpty && !requestID.isEmpty && !assistantID.isEmpty
            && !userID.isEmpty && self.userID.utf8.elementsEqual(userID.utf8)
            && scope == Self.digest(projectRoot + "\0" + sessionID) && promptDigest == Self.digest(prompt)
    }

    /// - Input: UTF-8 material or identity bytes.
    /// - Output: an opaque local comparison value.
    /// - What: compares a fresh selection without retaining the old source text.
    /// - Dependencies: CryptoKit.
    package static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}

/// Only the human observation form can supply a verification. In particular,
/// an answer from the model is always a statement, even if it says "passed".
package struct PointTaskEvent: Identifiable, Hashable, Codable, Sendable {
    package enum Kind: String, CaseIterable, Codable, Sendable {
        case request, statement, interrupted, requirement, constraint, decision, wait
        case observed, failed, withdrawn

        package var isReview: Bool { self == .observed || self == .failed }
    }

    package let id: UUID
    package let requestID: String
    package let sourceID: String
    package let kind: Kind
    package let detail: String
    package let reference: UUID?
    package let occurredAt: Date
    package let recordedAt: Date

    package init(id: UUID = UUID(), requestID: String, sourceID: String, kind: Kind, detail: String,
                 reference: UUID? = nil, occurredAt: Date, recordedAt: Date = Date()) {
        self.id = id
        self.requestID = requestID
        self.sourceID = sourceID
        self.kind = kind
        self.detail = Self.excerpt(detail)
        self.reference = reference
        self.occurredAt = occurredAt
        self.recordedAt = recordedAt
    }

    /// - Input: supplied note or existing message.
    /// - Output: bounded, single-line preview. Never include credential-bearing lines.
    /// - What: redact before truncation, including unknown secrets in assignments.
    /// - Dependencies: SecretRedactor.
    package static func excerpt(_ raw: String) -> String {
        let text = String(raw.prefix(4096))
        let lines = text.split(whereSeparator: \.isNewline).filter { line in
            line.range(of: #"(?i)(?:bearer\s|private key|(?:secret|token|password|passwd|api[_-]?key|authorization|пароль|токен)\s*[:=])"#,
                       options: .regularExpression) == nil
        }
        let clean = SecretRedactor.redact(lines.joined(separator: " "))
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > 320 ? String(clean.prefix(319)) + "…" : clean
    }
}

package struct PointTaskReview: Identifiable, Equatable, Sendable {
    package let requirement: PointTaskEvent
    package let evidence: PointTaskEvent?
    package var id: UUID { requirement.id }

    /// - Input: one owner's append-only, chronologically ordered observations.
    /// - Output: one independent status per requirement, linked by immutable ID.
    /// - What: claims, waits and observations of another requirement never count.
    /// - Dependencies: PointTaskEvent.
    package static func rows(_ events: [PointTaskEvent]) -> [Self] {
        let latest = latestEvidence(events)
        let withdrawn = Set(events.filter { $0.kind == .withdrawn }.compactMap(\.reference))
        return events.filter { $0.kind == .requirement && !withdrawn.contains($0.id) }.map { requirement in
            let proof = latest[requirement.id]
            return Self(requirement: requirement, evidence: proof.flatMap {
                $0.requestID.utf8.elementsEqual(requirement.requestID.utf8)
                    && $0.occurredAt >= requirement.occurredAt && !$0.detail.isEmpty ? $0 : nil
            })
        }
    }

    /// - Input: same-chat facts returned from the task store.
    /// - Output: explicit current constraints and decisions, plus the latest observations.
    /// - What: superseded, withdrawn and unconfirmed claims cannot become current facts.
    /// - Dependencies: chronological append order and requirement identity.
    package static func activeSources(_ events: [PointTaskEvent]) -> [PointTaskEvent] {
        let withdrawn = Set(events.filter { $0.kind == .withdrawn }.compactMap(\.reference))
        let checks = Dictionary(rows(events).map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        var facts: [PointTaskEvent] = []
        for event in events where !withdrawn.contains(event.id) {
            if event.kind == .constraint || event.kind == .decision {
                facts.append(event)
            } else if let check = checks[event.id], let proof = check.evidence {
                facts.append(event)
                facts.append(proof)
            }
        }
        let kept = facts.suffix(12)
        let ids = Set(kept.map(\.id))
        return kept.filter { item in item.reference.map { ids.contains($0) } ?? true }
    }

    /// - Input: one chat's ordered events.
    /// - Output: most recent observation for each requirement.
    /// - What: preserve superseded events for the timeline only.
    /// - Dependencies: explicit review role and immutable evidence ID.
    private static func latestEvidence(_ events: [PointTaskEvent]) -> [UUID: PointTaskEvent] {
        var proofs: [UUID: PointTaskEvent] = [:]
        for event in events where event.kind.isReview {
            if let target = event.reference { proofs[target] = event }
        }
        return proofs
    }
}
