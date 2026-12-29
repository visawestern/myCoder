import Foundation
import MyCoderCore

/// Content-free durable witness of the verified physical summary/successor
/// pair. Decoding it cannot recreate the live transport acceptance receipt.
struct OrdinaryCompactionArchivedResponse: Codable {
    private typealias Physical = OrdinaryCompactionPhysicalEvidence
    struct TerminalStamp: Codable {
        let kind: String
        let framing: String
        let status: Int
        let finishReason: String
        let payloadDigest: Data
        let payloadCount: Int
        let textDigest: Data

        init(_ terminal: OrdinaryCompactionVerifiedTerminal) {
            kind = terminal.kind.rawValue
            framing = terminal.framing.rawValue
            status = terminal.httpStatus
            finishReason = terminal.finishReason
            payloadDigest = terminal.payloadDigest
            payloadCount = terminal.payloadCount
            textDigest = terminal.normalizedTextDigest
        }

        var isValid: Bool {
            guard (200..<300).contains(status), payloadDigest.count == 32, textDigest.count == 32 else { return false }
            switch framing {
            case "sse": guard (1...32_768).contains(payloadCount) else { return false }
            case "completion": guard payloadCount == 1 else { return false }
            default: return false
            }
            switch kind {
            case "textStop": return finishReason == "stop"
            case "nativeTools": return finishReason == "tool_calls"
            case "outputLimit": return ["length", "max_tokens", "max_output_tokens"].contains(finishReason)
            default: return false
            }
        }
    }

    let version: Int
    let sourceDigest: Data
    let replacementDigest: Data
    let summaryCommand: UUID
    let summaryBodyDigest: Data
    let summaryBodyBytes: Int
    let summaryTextDigest: Data
    let successorCommand: UUID
    let successorBodyDigest: Data
    let successorBodyBytes: Int
    let summary: TerminalStamp
    let successor: TerminalStamp

    /// - Input: Actual live accepted response pair and the exact canonical journal payloads.
    /// - Output: Content-free immutable archive witness, never a reconstructed transport permission.
    /// - What: Record only validated terminal kinds, HTTP status, byte counts and digests.
    /// - Dependencies: OrdinaryCompactionPhysicalEvidence, SHA256.
    init(physical: OrdinaryCompactionPhysicalEvidence.Accepted, sourceData: Data, replacementData: Data) {
        version = 1
        sourceDigest = Physical.digest(sourceData)
        replacementDigest = Physical.digest(replacementData)
        summaryCommand = physical.summary.commandID
        summaryBodyDigest = physical.summary.bodyDigest
        summaryBodyBytes = physical.summary.bodyBytes
        summaryTextDigest = physical.summaryTextDigest
        successorCommand = physical.successor.commandID
        successorBodyDigest = physical.successor.bodyDigest
        successorBodyBytes = physical.successor.bodyBytes
        summary = .init(physical.summaryResponse.terminal)
        successor = .init(physical.successorResponse.terminal)
    }

    /// - Input: Exact stored canonical source/replacement and reservation summary proof.
    /// - Output: True only for coherent immutable physical terminal lineage.
    /// - What: Validate archived evidence structurally without minting a live response or reading raw provider payload.
    /// - Dependencies: stored digests, replacement owner, typed terminal shapes.
    func matches(sourceData: Data, replacementData: Data,
                 replacement: OrdinaryCompactionArchiveEvidence.Replacement,
                 command: UUID, summaryDigest: Data, summaryBytes: Int) -> Bool {
        version == 1 && sourceDigest == Physical.digest(sourceData)
            && replacementDigest == Physical.digest(replacementData)
            && summaryCommand == command && summaryBodyDigest == summaryDigest && summaryBodyBytes == summaryBytes
            && summaryBodyDigest.count == 32 && summaryBodyBytes > 0 && summaryBodyBytes <= 2_097_152
            && summary.isValid && summary.kind == "textStop" && summary.finishReason == "stop"
            && summaryTextDigest == summary.textDigest
            && OrdinaryCompactionArchiveEvidence.verifiedFrameSummaryDigest(frame: replacement.frame) == summaryTextDigest
            && successor.isValid && successorCommand == replacement.successorRequest
            && successorBodyDigest == replacement.successorDigest && successorBodyBytes == replacement.successorBytes
            && successorBodyDigest.count == 32 && successorBodyBytes > 0
    }
}
