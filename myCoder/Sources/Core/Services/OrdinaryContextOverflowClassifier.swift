import Foundation

/// Positive, attempt-scoped evidence of a provider's input-context rejection.
/// This is not a generic retry policy, model instruction, or authorization.
/// Only a host transport adapter that captured a complete actual response may
/// supply the observation. Recheck the current owner before any compaction or POST.
package enum OrdinaryContextOverflowClassifier {
    /// Immutable identities minted/captured by the host for one physical POST.
    /// Exact UTF-8 identities must be copied as bytes: unlike Swift String
    /// equality, Data does not merge canonically equivalent identifiers.
    /// The route epoch also changes if the selected endpoint/configuration changes.
    package struct Owner: Equatable, Sendable {
        package let chatID: Data
        package let turnID: UUID
        package let requestID: UUID
        package let attemptID: UUID
        package let routeEpochID: UUID
        package let providerID: Data
        package let modelID: Data

        package init(chatID: Data, turnID: UUID, requestID: UUID, attemptID: UUID,
                     routeEpochID: UUID, providerID: Data, modelID: Data) {
            self.chatID = chatID
            self.turnID = turnID
            self.requestID = requestID
            self.attemptID = attemptID
            self.routeEpochID = routeEpochID
            self.providerID = providerID
            self.modelID = modelID
        }

        var hasIdentity: Bool { !chatID.isEmpty && !providerID.isEmpty && !modelID.isEmpty }
    }

    package enum API: Equatable, Sendable {
        /// The actual Chat Completions response adapter, not a guessed vendor name.
        case openAICompatibleChatCompletions
        case unsupported
    }

    package enum Body: Equatable, Sendable {
        case complete(Data)
        /// Truncated capture, incomplete HTTP framing or otherwise unknown.
        case incomplete
    }

    package enum PayloadState: Equatable, Sendable {
        /// The physical attempt has not yielded any accepted model payload.
        case noAcceptedModelPayload
        case acceptedOrUnknown
    }

    package struct HTTPResponse: Equatable, Sendable {
        package let owner: Owner
        package let api: API
        package let status: Int
        package let body: Body
        package let payloadState: PayloadState

        package init(owner: Owner, api: API, status: Int, body: Body, payloadState: PayloadState) {
            self.owner = owner
            self.api = api
            self.status = status
            self.body = body
            self.payloadState = payloadState
        }
    }

    package enum Observation: Equatable, Sendable {
        case httpResponse(HTTPResponse)
        case transportFailure
        case endOfStream
        case providerFinish
        case cancellation
    }

    /// Only one exact code in one supported shape is recognized. Other
    /// provider-specific code/status combinations require separate evidence.
    package enum Code: Equatable, Sendable {
        case contextLengthExceeded
    }

    /// A classification fact only, with no raw error or request contents.
    /// The caller must not log or transmit the internal owner IDs.
    package struct Receipt: Equatable, Sendable {
        package let owner: Owner
        package let httpStatus: Int
        package let code: Code

        fileprivate init(owner: Owner) {
            self.owner = owner
            httpStatus = 400
            code = .contextLengthExceeded
        }
    }

    private static let maximumEnvelopeBytes = 64 * 1024
    private static let maximumJSONDepth = 64

    /// - Input: an actual host-captured observation and the exact current owner.
    /// - Output: a positive structured input-context receipt, or nil (unproven).
    /// - What: accepts only complete OpenAI-compatible Chat Completions HTTP 400
    ///   rejection with exact error.code and no contradictory output/error type.
    /// - Dependencies: bounded JSON evidence and exact owner byte equality.
    package static func classify(_ observation: Observation, currentOwner: Owner) -> Receipt? {
        guard case .httpResponse(let response) = observation,
              currentOwner.hasIdentity, response.owner == currentOwner,
              response.api == .openAICompatibleChatCompletions,
              response.status == 400, response.payloadState == .noAcceptedModelPayload,
              case .complete(let data) = response.body, isContextRejection(data) else { return nil }
        return Receipt(owner: currentOwner)
    }

    /// - Input: complete raw bytes of one eligible error response.
    /// - Output: true only for the exact supported error envelope.
    /// - What: reject malformed/ambiguous fields, duplicate keys, nested code,
    ///   free-form message matches, output-cap parameters and response envelopes.
    /// - Dependencies: JSONValue and bounded structural member verification.
    private static func isContextRejection(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maximumEnvelopeBytes,
              String(data: data, encoding: .utf8) != nil,
              let rawCount = rawMemberCount(data),
              let json = JSONValue.parsedIfJSON(data), allMembersSurvived(json, rawCount: rawCount),
              let root = json.objectValue, root["choices"] == nil, root["output"] == nil,
              let error = root["error"]?.objectValue,
              error["code"]?.stringValue?.utf8.elementsEqual("context_length_exceeded".utf8) == true
        else { return false }
        // A missing/null optional field adds no evidence. An explicit other
        // type or output-cap parameter can contradict an input rejection.
        if let type = error["type"], type != .null {
            guard type.stringValue?.utf8.elementsEqual("invalid_request_error".utf8) == true else {
                return false
            }
        }
        if let param = error["param"], param != .null {
            guard param.stringValue?.utf8.elementsEqual("messages".utf8) == true else { return false }
        }
        return true
    }

    /// - Input: bounded UTF-8 bytes expected to contain one root JSON object.
    /// - Output: raw count of unquoted member delimiters, or nil for unsafe structure.
    /// - What: bound nesting before decoding, reject trailing comma/root garbage,
    ///   and count member separators before a dictionary may collapse duplicate keys.
    ///   JSONValue still validates the actual JSON grammar and scalar values.
    /// - Dependencies: JSON structural UTF-8 bytes and a fixed depth bound.
    private static func rawMemberCount(_ bytes: Data) -> Int? {
        var count = 0
        var expectedClosers: [UInt8] = []
        var quoted = false
        var escaped = false
        var sawRootClose = false
        var previousStructuralByte: UInt8?
        for byte in bytes {
            if quoted {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { quoted = false }
                continue
            }
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            guard !sawRootClose else { return nil }
            if expectedClosers.isEmpty {
                guard previousStructuralByte == nil, byte == 0x7B else { return nil }
            }
            switch byte {
            case 0x22: quoted = true
            case 0x7B, 0x5B:
                guard expectedClosers.count < maximumJSONDepth else { return nil }
                expectedClosers.append(byte == 0x7B ? 0x7D : 0x5D)
            case 0x7D, 0x5D:
                guard previousStructuralByte != 0x2C, expectedClosers.popLast() == byte else { return nil }
                if expectedClosers.isEmpty { sawRootClose = true }
            case 0x3A: count += 1
            default: break
            }
            previousStructuralByte = byte
        }
        guard sawRootClose, !quoted, !escaped, expectedClosers.isEmpty else { return nil }
        return count
    }

    /// - Input: the decoded root and the original raw member count.
    /// - Output: true only when every original member survived dictionary decoding.
    /// - What: detect duplicate/collapsed keys at every depth, including escaped
    ///   names and nested arrays. Never retain the provider's body after classification.
    /// - Dependencies: JSONValue and the bounded raw count.
    private static func allMembersSurvived(_ root: JSONValue, rawCount: Int) -> Bool {
        var remaining = rawCount
        var pending = [root]
        while let value = pending.popLast() {
            switch value {
            case .object(let object):
                guard object.count <= remaining else { return false }
                remaining -= object.count
                pending.append(contentsOf: object.values)
            case .array(let array):
                pending.append(contentsOf: array)
            default:
                break
            }
        }
        return remaining == 0
    }
}
