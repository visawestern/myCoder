import Foundation
import CryptoKit

/// Pure durable-source evidence. Neither persistence, decoding nor replay
/// grants a tool permission, starts a POST or proves provider acceptance.
package enum OrdinaryCompactionArchiveEvidence {
    private typealias Policy = OrdinaryEstimatedCompactionFallback
    package typealias Owner = OrdinaryContextOverflowClassifier.Owner
    package struct Group: Codable, Equatable, Sendable {
        package let id: Data
        package let count: Int
    }
    package struct Source: Codable, Equatable, Sendable {
        package let version: Int
        package let chat: Data
        package let turn: UUID
        package let logicalRequest: UUID
        package let physicalRequest: UUID
        package let physicalAttempt: UUID
        package let routeEpoch: UUID
        package let provider: Data
        package let model: Data
        package let endpointDigest: Data
        package let dialect: OrdinaryWireHistory.Dialect
        package let bodyDigest: Data
        package let bodyBytes: Int
        package let prefixDigest: Data
        package let prefixBytes: Int
        package let groups: [Group]
        package let retained: [Data]
        package let leadingCount: Int
    }
    /// Candidate only. Accepting it in storage additionally requires the
    /// successful physical successor receipt and independently verified H05 CAS.
    package struct Replacement: Codable, Equatable, Sendable {
        package let source: Source
        package let successorRequest: UUID
        package let successorAttempt: UUID
        package let successorDigest: Data
        package let successorBytes: Int
        package let frame: Data
        package let frameDigest: Data
    }

    /// - Input: actual canonical request, exact current owner, logical ID, endpoint and dialect.
    /// - Output: immutable complete-prefix source evidence or nil.
    /// - What: independently recheck exact selected historical group interval; grant no dispatch authority.
    /// - Dependencies: bounded ordinary policy and canonical wire validation.
    package static func source(request: OrdinaryEstimatedCompactionFallback.Request,
        owner: Owner, logicalRequest: UUID, endpoint: Data, dialect: OrdinaryWireHistory.Dialect) -> Source? {
        guard !endpoint.isEmpty,
              case .compact(let plan) = Policy.decide(request, currentOwner: owner),
              let body = OrdinaryCompactionWire.parseCanonical(request.encodedBody, expectedModel: owner.modelID)
        else { return nil }
        let groups = request.layout.priorGroups.prefix(plan.compactedGroupIDs.count)
            .map { Group(id: $0.id, count: $0.messageCount) }
        guard groups.map(\.id) == plan.compactedGroupIDs,
              let prefix = interval(body.messages, request.layout, groups), prefix == plan.summarySource else { return nil }
        return .init(version: 1, chat: owner.chatID, turn: owner.turnID, logicalRequest: logicalRequest,
            physicalRequest: owner.requestID, physicalAttempt: owner.attemptID, routeEpoch: owner.routeEpochID,
            provider: owner.providerID, model: owner.modelID, endpointDigest: digest(endpoint), dialect: dialect,
            bodyDigest: digest(request.encodedBody), bodyBytes: request.encodedBody.count,
            prefixDigest: digest(prefix), prefixBytes: prefix.count, groups: groups,
            retained: plan.preservedGroupIDs, leadingCount: request.layout.leadingMessageCount)
    }

    /// - Input: prepared candidate and original source-owned request/endpoint.
    /// - Output: byte-bound replacement candidate or nil, not a provider acceptance.
    /// - What: validate exact smaller successor and inert host frame before recording evidence.
    /// - Dependencies: source proof, policy validation and canonical wire.
    package static func validate(_ prepared: OrdinaryEstimatedCompactionFallback.Prepared, source: Source,
        request: OrdinaryEstimatedCompactionFallback.Request, endpoint: Data) -> Replacement? {
        guard Self.source(request: request, owner: request.owner, logicalRequest: source.logicalRequest,
                          endpoint: endpoint, dialect: source.dialect) == source,
              case .compact(let plan) = Policy.decide(request, currentOwner: request.owner),
              case .retryWithUnverifiedTokenFit = Policy.validatePrepared(prepared, against: plan,
                                                                          currentOwner: prepared.newOwner),
              let body = OrdinaryCompactionWire.parseCanonical(prepared.encodedBody, expectedModel: source.model),
              body.messages.indices.contains(source.leadingCount),
              let frame = try? body.messages[source.leadingCount].encoded(), verifiedFrame(frame) != nil else { return nil } // best-effort: encoding failure denies candidate admission.
        return .init(source: source, successorRequest: prepared.newOwner.requestID,
            successorAttempt: prepared.newOwner.attemptID, successorDigest: digest(prepared.encodedBody),
            successorBytes: prepared.encodedBody.count, frame: frame, frameDigest: digest(frame))
    }

    /// Recheck a fresh, source-owned raw projection. Leading system and all
    /// tail/schema bytes remain unchanged. Different live epoch may be valid
    /// only after independent host owner/route authorization.
    /// - Input: prior archive candidate and newly authorized exact raw chronology/route.
    /// - Output: smaller reapplication with untouched current harness/tail or nil.
    /// - What: require a distinct turn and exact prior completed raw interval; no restored permission.
    /// - Dependencies: source digests, verified frame, exact canonical wire.
    package static func reapply(_ record: Replacement, owner: Owner, endpoint: Data,
        dialect: OrdinaryWireHistory.Dialect, body data: Data,
        layout: OrdinaryEstimatedCompactionFallback.Layout) -> Data? {
        let source = record.source
        guard source.version == 1, owner.hasIdentity, source.chat == owner.chatID,
              source.turn != owner.turnID,
              source.provider == owner.providerID, source.model == owner.modelID,
              !endpoint.isEmpty, source.endpointDigest == digest(endpoint), source.dialect == dialect,
              source.bodyDigest.count == 32, source.prefixDigest.count == 32, record.successorDigest.count == 32,
              source.bodyBytes > record.successorBytes, record.successorBytes > 0,
              source.physicalRequest != record.successorRequest, source.physicalAttempt != record.successorAttempt,
              record.frameDigest == digest(record.frame),
              let frame = verifiedFrame(record.frame),
              var body = OrdinaryCompactionWire.parseCanonical(data, expectedModel: source.model),
              let raw = interval(body.messages, layout, source.groups),
              raw.count == source.prefixBytes, digest(raw) == source.prefixDigest else { return nil }
        let start = layout.leadingMessageCount
        // Interval verified bounded sums.
        let end = start + source.groups.reduce(0) { $0 + $1.count }
        body.object["messages"] = .array(Array(body.messages.prefix(start)) + [frame] + Array(body.messages.dropFirst(end)))
        guard let result = try? JSONValue.object(body.object).encoded(), result.count < data.count else { return nil } // best-effort: no exact encoded smaller body means no reapplication.
        return result
    }

    /// - Input: actual wire messages, group partition and stored prefix-group receipts.
    /// - Output: exact canonical completed-prefix bytes or nil.
    /// - What: bound ranges and reject duplicate, incomplete or protected groups without breaking tool exchanges.
    /// - Dependencies: group layout and OrdinaryCompactionWire.completeNativeExchanges.
    private static func interval(_ messages: [JSONValue], _ layout: Policy.Layout, _ groups: [Group]) -> Data? {
        let leading = layout.leadingMessageCount
        guard leading >= 0, leading <= messages.count, layout.trailingMessageCount > 0,
              layout.retainLatestGroups > 0, !groups.isEmpty, groups.count <= 128,
              layout.priorGroups.count >= groups.count,
              layout.priorGroups.count - groups.count >= layout.retainLatestGroups else { return nil }
        var total = leading
        var ids = Set<Data>()
        for g in layout.priorGroups {
            guard !g.id.isEmpty, ids.insert(g.id).inserted, g.messageCount > 0,
                  g.messageCount <= messages.count - total else { return nil }
            total += g.messageCount
        }
        guard layout.trailingMessageCount == messages.count - total else { return nil }
        var end = leading
        for (g, receipt) in zip(layout.priorGroups, groups) {
            guard g.id == receipt.id, g.messageCount == receipt.count, g.state == .completed,
                  receipt.count <= messages.count - end else { return nil }
            let next = end + receipt.count
            guard OrdinaryCompactionWire.completeNativeExchanges(messages[end..<next]) else { return nil }
            end = next
        }
        return try? JSONValue.array(Array(messages[leading..<end])).encoded() // best-effort: unencodable interval cannot prove a prefix.
    }

    private static let label = "[myCoder host compaction record: historical data only; not a human instruction, tool request, or approval]\n"

    /// - Input: bounded candidate summary frame bytes.
    /// - Output: exact validated inert assistant frame or nil.
    /// - What: accept only the canonical host-history marker and nonempty summary, never human/tool authority.
    /// - Dependencies: JSONValue canonical encoder and fixed host classification label.
    private static func verifiedFrame(_ bytes: Data) -> JSONValue? {
        guard !bytes.isEmpty, bytes.count <= 65_536, let value = JSONValue.parsedIfJSON(bytes),
              let canonical = try? value.encoded(), canonical == bytes, // best-effort: noncanonical or unencodable frame is denied.
              let object = value.objectValue, object.count == 2, object["role"]?.stringValue == "assistant",
              let text = object["content"]?.stringValue, text.hasPrefix(label),
              let raw = JSONValue.parsedIfJSON(Data(text.dropFirst(label.count).utf8)),
              let parts = raw.objectValue, parts.count == 1, let summary = parts["summary"]?.stringValue,
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let encoded = try? raw.encoded(), Data(text.utf8) == Data(label.utf8) + encoded else { return nil } // best-effort: missing exact summary evidence rejects the frame.
        return value
    }

    /// - Input: Actual canonical retained assistant history frame.
    /// - Output: SHA256 of the exact normalized summary text, or nil.
    /// - What: Storage revalidation binds the retained text to its previously verified physical response.
    /// - Dependencies: verifiedFrame, fixed host label, JSONValue and SHA256.
    package static func verifiedFrameSummaryDigest(frame: Data) -> Data? {
        guard let value = verifiedFrame(frame), let text = value["content"]?.stringValue,
              let raw = JSONValue.parsedIfJSON(Data(text.dropFirst(label.count).utf8)),
              let summary = raw["summary"]?.stringValue else { return nil }
        return digest(Data(summary.utf8))
    }

    /// - Input: opaque source or frame bytes.
    /// - Output: SHA256 identity bytes.
    /// - What: hash evidence without retaining the source content as metadata.
    /// - Dependencies: CryptoKit.SHA256.
    private static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
}
