import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Bounded original plan facts, never an authority to change the saved graph.
package struct StrategyPlanReviewContext: Codable, Sendable {
    package struct Requirement: Codable, Sendable {
        package let key: String
        package let title: String
        package let detail: String
        package let acceptance: String?
    }
    package struct Node: Codable, Sendable {
        package let key: String
        package let title: String
        package let detail: String
        package let status: String
        package let acceptance: String?
        package let dependsOn: [String]
    }
    package let specification: String
    package let requirements: [Requirement]
    package let tasks: [Node]
}

/// Deterministic byte representation of typed review data. The displayed
/// canonical JSON escapes markup characters before hashing; the verifier
/// compares that exact candidate, rather than unconstrained report prose.
package enum StrategyPlanCandidateProof {
    package static let maximumCandidateBytes = 65_536
    package static let maximumReviewBytes = 32_768

    /// - Input: a bounded typed change or stored review facts.
    /// - Output: exact deterministic JSON safe inside an untrusted-data envelope.
    /// - What: no raw external instructions or active markup boundary escapes.
    /// - Dependencies: sorted JSONEncoder and literal safe escapes.
    package static func canonicalJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let raw = String(decoding: try encoder.encode(value), as: UTF8.self)
        return raw.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
    }

    /// - Input: exact typed proposed change.
    /// - Output: lowercase SHA-256 of the canonical displayed candidate.
    /// - What: bind independent review to the same semantic graph delta.
    /// - Dependencies: bounded canonical JSON and SHA256.
    package static func digest(_ change: StrategyPlanChange) throws -> String {
        let data = Data(try canonicalJSON(change).utf8)
        guard !data.isEmpty, data.count <= maximumCandidateBytes else { throw StrategyPlanError.invalidGraph }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// - Input: actual final verifier text and exact candidate digest.
    /// - Output: one exact digest line immediately preceding standalone PASS.
    /// - What: a generic PASS, quoted/duplicate/wrong digest or trailing text does not verify the candidate.
    /// - Dependencies: exact plaintext footer and balanced Markdown fence state.
    package static func accepts(_ verifierText: String, digest: String) -> Bool {
        var lines = verifierText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        let label = "STRATEGY_PLAN_CHANGE_SHA256:"
        guard digest.utf8.count == 64, lines.count >= 2,
              lines[lines.count - 2].utf8.elementsEqual((label + " " + digest).utf8),
              lines[lines.count - 1].utf8.elementsEqual("VERDICT: PASS".utf8),
              lines.filter({ $0.trimmingCharacters(in: .whitespaces).hasPrefix(label) }).count == 1
        else { return false }
        return footerIsPlaintext(lines.dropLast(2))
    }

    /// - Input: exact bytes before a proposed worker's line-start fenced candidate.
    /// - Output: true only at an ordinary plaintext boundary, not an unclosed fence or lazy quote.
    /// - What: an actual worker must propose the typed block; quoted examples cannot become proposal authority.
    /// - Dependencies: same conservative Markdown boundary recognition as independent verifier footer.
    package static func permitsWorkerCandidateBoundary(_ prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        var lines = prefix.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // The last empty component represents the line separator before the marker, not a blank quote-ending line.
        guard lines.last == "" else { return false }
        lines.removeLast()
        return footerIsPlaintext(lines[...])
    }

    /// - Input: report lines before the exact two-line verdict footer.
    /// - Output: false inside an unclosed backtick/tilde fence or lazy quote paragraph.
    /// - What: do not interpret code/quoted lookalikes as the verifier's own approval.
    /// - Dependencies: line boundaries and conservative Markdown fence recognition.
    private static func footerIsPlaintext(_ prefix: ArraySlice<String>) -> Bool {
        var fence: (mark: UInt8, count: Int)?
        var quoted = false
        for line in prefix {
            let bytes = line.utf8
            let content = bytes.drop(while: { $0 == 32 })
            if bytes.count - content.count <= 3, let mark = content.first, mark == 96 || mark == 126 {
                let count = content.prefix(while: { $0 == mark }).count
                if count >= 3 {
                    if let active = fence {
                        if mark == active.mark, count >= active.count,
                           content.dropFirst(count).allSatisfy({ $0 == 32 || $0 == 9 }) { fence = nil }
                    } else {
                        fence = (mark, count)
                    }
                    continue
                }
            }
            guard fence == nil else { continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                quoted = false
            } else if content.drop(while: { $0 == 9 || $0 == 32 }).first == 62 {
                quoted = true
            }
        }
        return fence == nil && !quoted
    }
}

extension StrategyPlanGraph {
    /// - Input: the actual bounded pre-search saved graph.
    /// - Output: exact original constraints/keys/dependencies for a typed review or refusal.
    /// - What: no active graph changes, no clipped requirements or arbitrary selected-project fallback.
    /// - Dependencies: checked graph rows and bounded canonical data.
    func reviewContext() throws -> StrategyPlanReviewContext {
        guard try nodes.allSatisfy({ row in
            let id = try Self.text(row, 1)
            let key = try Self.text(row, 4)
            let status = try Self.text(row, 8)
            return Self.validKey(id) && Self.validKey(key)
                && ["done", "skipped", "pending", "failed", "blocked"].contains(status)
        }), try links.allSatisfy({
            ["done", "completed", "failed", "cancelled", "closed", "skipped"].contains(try Self.text($0, 5))
        }) else { throw StrategyPlanError.invalidGraph }
        let known = try nodes.map { (Data(try Self.text($0, 1).utf8), try Self.text($0, 4)) }
        guard Set(known.map(\.0)).count == known.count, Set(known.map(\.1)).count == known.count
        else { throw StrategyPlanError.invalidGraph }
        let byID = Dictionary(uniqueKeysWithValues: known)
        var dependencies: [String: [String]] = [:]
        for edge in edges {
            guard let from = byID[Data(try Self.text(edge, 3).utf8)],
                  let to = byID[Data(try Self.text(edge, 4).utf8)]
            else { throw StrategyPlanError.invalidGraph }
            dependencies[from, default: []].append(to)
        }
        let req = try requirements.map {
            StrategyPlanReviewContext.Requirement(key: try Self.text($0, 4), title: try Self.text($0, 5),
                detail: try Self.text($0, 6), acceptance: $0[9] as? String)
        }
        let tasks = try nodes.sorted {
            let left = try Self.integer($0, 9), right = try Self.integer($1, 9)
            if left == right { return try Self.text($0, 4) < Self.text($1, 4) }
            return left < right
        }.map { row in
            let key = try Self.text(row, 4)
            return StrategyPlanReviewContext.Node(key: key, title: try Self.text(row, 5),
                detail: try Self.text(row, 6), status: try Self.text(row, 8), acceptance: row[10] as? String,
                dependsOn: (dependencies[key] ?? []).sorted())
        }
        let result = StrategyPlanReviewContext(specification: try Self.text(revision, 4), requirements: req, tasks: tasks)
        guard try StrategyPlanCandidateProof.canonicalJSON(result).utf8.count <= StrategyPlanCandidateProof.maximumReviewBytes
        else { throw StrategyPlanError.invalidGraph }
        return result
    }
}

extension DatabaseManager {
    /// - Input: actual captured base, parent terminal task, physical replies and the typed candidate.
    /// - Output: durable proposal with exact independently verified candidate digest; no acceptance.
    /// - What: the actual model-derived route never falls back to a generic PASS on report prose.
    /// - Dependencies: canonical change digest and existing receipt-checked proposal transaction.
    package func recordVerifiedStrategyPlanChange(base: StrategyPlanBaseReceipt, task: ExpectedTask,
        worker: ExpectedTaskChildTerminalReceipt, verifier: ExpectedTaskChildTerminalReceipt,
        workerText: String, verifierText: String, change: StrategyPlanChange) throws -> StrategyPlanProposalReceipt {
        let digest = try StrategyPlanCandidateProof.digest(change)
        return try recordStrategyPlanProposal(base: base, task: task, worker: worker, verifier: verifier,
            workerText: workerText, verifierText: verifierText, change: change, verifiedCandidateDigest: digest)
    }
}
