import Foundation
import CryptoKit
import MyCoderCore

package enum OrdinaryWireLedgerError: Error, Equatable, Sendable {
    case invalidOwner, staleStorage, staleAttempt, invalidRevision, invalidLedger
    case invalidPlaceholder, bodyWriteDenied, requiresConfirmedRecovery
}

enum OrdinaryWireLedgerCodec {
    typealias Wire = OrdinaryWireHistory

    /// - Input: Typed encodable wire record.
    /// - Output: Deterministic JSON bytes or encoding error.
    /// - What: Preserve raw tool/history values in canonical sorted-key local bytes.
    /// - Dependencies: JSONEncoder.
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// - Input: Actual prepared current user wire content.
    /// - Output: SHA256 of exact deterministic content bytes.
    /// - What: Bind the prepared input to the authorized raw authored source.
    /// - Dependencies: encode, CryptoKit.SHA256.
    static func preparedUserHash(_ content: Wire.Content) throws -> Data {
        Data(SHA256.hash(data: try encode(content)))
    }

    /// - Input: Two typed encodable captured values.
    /// - Output: Whether exact canonical JSON bytes match.
    /// - What: Reject changes to previously observed events without Unicode normalization.
    /// - Dependencies: encode.
    static func equal<T: Encodable>(_ a: T, _ b: T) throws -> Bool {
        try encode(a) == encode(b)
    }

    /// - Input: Two wire owners, including attempt UUID.
    /// - Output: Byte-exact identity equality.
    /// - What: Require same session/user/assistant and same attempt.
    /// - Dependencies: UTF-8 byte equality.
    static func ownerMatches(_ a: Wire.Owner, _ b: Wire.Owner) -> Bool {
        a.sessionID.utf8.elementsEqual(b.sessionID.utf8) && a.userID.utf8.elementsEqual(b.userID.utf8)
            && a.assistantID.utf8.elementsEqual(b.assistantID.utf8) && a.attemptID == b.attemptID
    }

    /// - Input: Typed captured turn with events/state/version.
    /// - Output: Void if structurally valid, otherwise invalidLedger.
    /// - What: Require original user, consecutive events, exact ordered tool call/results and valid terminal answer.
    /// - Dependencies: Wire.Turn, typed native/emulated batches.
    static func validate(_ turn: Wire.Turn) throws {
        let ids = [turn.owner.sessionID, turn.owner.userID, turn.owner.assistantID]
        guard turn.version == Wire.Turn.currentVersion,
              ids.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }),
              Data(ids[1].utf8) != Data(ids[2].utf8),
              let first = turn.events.first, case .user = first.event
        else { throw OrdinaryWireLedgerError.invalidLedger }
        if turn.state == .completed {
            guard let last = turn.events.last, case .assistant(let content) = last.event,
                  !content.text.isEmpty || content.parts?.isEmpty == false
            else { throw OrdinaryWireLedgerError.invalidLedger }
        }
        for (i, stamped) in turn.events.enumerated() {
            guard stamped.ordinal == i else { throw OrdinaryWireLedgerError.invalidLedger }
            switch stamped.event {
            case .user:
                guard i == 0 else { throw OrdinaryWireLedgerError.invalidLedger }
            case .native(let batch):
                var seen = Set<Data>()
                guard !batch.calls.isEmpty, batch.calls.allSatisfy({
                    !$0.id.isEmpty && !$0.id.utf8.contains(0) && !$0.name.isEmpty && seen.insert(Data($0.id.utf8)).inserted
                }) else { throw OrdinaryWireLedgerError.invalidLedger }
                let callsByID = Dictionary(uniqueKeysWithValues: batch.calls.map { (Data($0.id.utf8), $0) })
                var results = Set<Data>()
                for result in batch.results {
                    let key = Data(result.callID.utf8)
                    guard seen.contains(key), results.insert(key).inserted,
                          result.kind != .unresolved || result.wireText == nil
                    else { throw OrdinaryWireLedgerError.invalidLedger }
                    if let physical = result.physicalRead {
                        guard result.kind == .observed, result.physicalReadFailure == nil,
                              let call = callsByID[key],
                              physical.matches(call: call.nativeCall, returnedText: result.wireText)
                        else { throw OrdinaryWireLedgerError.invalidLedger }
                    }
                    if let failure = result.physicalReadFailure {
                        guard result.kind == .observed, result.physicalRead == nil,
                              let call = callsByID[key],
                              failure.matches(call: call.nativeCall, returnedText: result.wireText)
                        else { throw OrdinaryWireLedgerError.invalidLedger }
                    }
                }
                guard batch.results.map({ Data($0.callID.utf8) })
                    == batch.calls.map({ Data($0.id.utf8) }).filter({ results.contains($0) })
                else { throw OrdinaryWireLedgerError.invalidLedger }
                if batch.wireWasAppended {
                    guard results == seen, batch.results.allSatisfy({ $0.wireText != nil && $0.kind != .unresolved })
                    else { throw OrdinaryWireLedgerError.invalidLedger }
                } else if i != turn.events.count - 1 || turn.state == .completed {
                    throw OrdinaryWireLedgerError.invalidLedger
                }
            case .emulated(let batch):
                var seen = Set<Data>()
                guard !batch.observations.isEmpty, batch.observations.allSatisfy({
                    guard let id = $0.recordedID, !id.isEmpty, !$0.idContainsNUL,
                          let name = $0.name, !name.isEmpty, $0.recordedArguments != nil else { return false }
                    return seen.insert(Data(id.utf8)).inserted
                }) else { throw OrdinaryWireLedgerError.invalidLedger }
                guard batch.observations.allSatisfy({ observation in
                    if let kind = observation.resultKind {
                        return kind == .unresolved ? observation.recordedResult == nil : observation.recordedResult != nil
                    }
                    return observation.recordedResult == nil
                }) else { throw OrdinaryWireLedgerError.invalidLedger }
                for observation in batch.observations {
                    if let physical = observation.physicalRead {
                        guard observation.resultKind == .observed, observation.physicalReadFailure == nil,
                              let name = observation.name, let id = observation.recordedID,
                              let args = observation.recordedArguments,
                              physical.matches(call: .init(id: id, name: name, arguments: args,
                                  argumentSource: .emulated), returnedText: observation.recordedResult)
                        else { throw OrdinaryWireLedgerError.invalidLedger }
                    }
                    if let failure = observation.physicalReadFailure {
                        guard observation.resultKind == .observed, observation.physicalRead == nil,
                              let name = observation.name, let id = observation.recordedID,
                              let args = observation.recordedArguments,
                              failure.matches(call: .init(id: id, name: name, arguments: args,
                                  argumentSource: .emulated), returnedText: observation.recordedResult)
                        else { throw OrdinaryWireLedgerError.invalidLedger }
                    }
                }
                if batch.postedFeedback != nil {
                    guard batch.observations.allSatisfy({
                        $0.recordedResult != nil && $0.resultKind != nil && $0.resultKind != .unresolved
                    }) else { throw OrdinaryWireLedgerError.invalidLedger }
                } else if i != turn.events.count - 1 || turn.state == .completed {
                    throw OrdinaryWireLedgerError.invalidLedger
                }
            case .assistant, .host: break
            }
        }
    }

    /// Host actor checkpoints either append one immutable event, advance the
    /// most recent pending batch, or set a final state. Previously observed
    /// results and the original prepared user bytes are never rewritten.
    /// - Input: Current candidate checkpoint and previous durable checkpoint.
    /// - Output: Whether candidate only appends/advances the allowed exact attempt.
    /// - What: Reject rewriting prior observations, stale terminal changes or fabricated tool outcomes.
    /// - Dependencies: validate, equal, ownerMatches.
    static func extends(_ next: Wire.Turn, previous: Wire.Turn) throws -> Bool {
        try validate(next)
        guard ownerMatches(next.owner, previous.owner), previous.state == .inFlight,
              next.events.count >= previous.events.count,
              next.events.count - previous.events.count <= 1 else { return false }
        if next.events.count > previous.events.count {
            for (a, b) in zip(previous.events, next.events) where try !equal(a, b) { return false }
            return next.state == .inFlight
        }
        for (a, b) in zip(previous.events.dropLast(), next.events.dropLast()) where try !equal(a, b) {
            return false
        }
        guard let old = previous.events.last, let fresh = next.events.last else { return false }
        if try equal(old, fresh) { return next.state != .inFlight }
        guard next.state == .inFlight else { return false }
        switch (old.event, fresh.event) {
        case let (.native(a), .native(b)):
            guard !a.wireWasAppended, try equal(a.assistant, b.assistant),
                  try equal(a.calls, b.calls) else { return false }
            var dictionary = [Data: Wire.Result]()
            for result in b.results { dictionary[Data(result.callID.utf8)] = result }
            for result in a.results {
                guard let same = dictionary[Data(result.callID.utf8)], try equal(result, same) else { return false }
            }
            return b.results.count >= a.results.count
        case let (.emulated(a), .emulated(b)):
            guard a.postedFeedback == nil, try equal(a.assistant, b.assistant),
                  a.observations.count == b.observations.count else { return false }
            for (old, fresh) in zip(a.observations, b.observations) {
                guard try equal(old.name, fresh.name), try equal(old.recordedID, fresh.recordedID),
                      try equal(old.recordedArguments, fresh.recordedArguments) else { return false }
                if old.recordedResult != nil || old.resultKind != nil {
                    guard try equal(old, fresh) else { return false }
                }
            }
            return true
        default: return false
        }
    }

    private static let displayOnly = Set(["reasoning", "step_start", "step_finish", "route_info",
                                          "compiled_context", "orchestrator_note", "context_assembly"])

    /// Byte-sensitive author source identity: the ordinary writer duplicates
    /// human text in body and parts, and stores actual image payloads in
    /// parts. Ignore only known renderer bookkeeping, not authored data.
    /// - Input: Actual raw authored body and ordered persisted parts.
    /// - Output: SHA256 source identity preserving nil, empty and exact UTF-8.
    /// - What: Hash semantic authored source and exclude only documented renderer bookkeeping.
    /// - Dependencies: CryptoKit.SHA256, length framing.
    static func authoredHash(body: String, parts: [MessagePartRecord]) -> Data {
        var digest = SHA256()
        /// - Input: Optional exact authored field.
        /// - Output: Updates the enclosing digest.
        /// - What: Bind nil versus present plus byte length and exact bytes.
        /// - Dependencies: SHA256, withUnsafeBytes.
        func add(_ value: String?) {
            guard let value else {
                digest.update(data: Data([0]))
                return
            }
            let bytes = Data(value.utf8)
            var size = UInt64(bytes.count).bigEndian
            digest.update(data: Data([1]))
            withUnsafeBytes(of: &size) { digest.update(data: Data($0)) }
            digest.update(data: bytes)
        }
        add(body)
        for part in parts where !displayOnly.contains(part.type) {
            add(part.id)
            add(part.messageId)
            add(part.type)
            add(String(part.sequenceOrder))
            add(part.content)
            add(part.toolName)
            add(part.toolArgs)
            add(part.toolResult)
            add(part.toolCallId)
        }
        return Data(digest.finalize())
    }
}

private extension OrdinaryWireHistory.HistoricalTool {
    var idContainsNUL: Bool { recordedID?.utf8.contains(0) == true }
}
