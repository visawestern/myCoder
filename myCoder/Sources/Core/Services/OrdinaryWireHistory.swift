import Foundation

/// The ordinary agent's logical wire history. An owner supplies one coherent,
/// ordered snapshot; this type does not read a feed, cap history or select by topic.
package enum OrdinaryWireHistory {
    package enum Dialect: String, Codable, Sendable {
        case native, text
    }

    package enum TurnState: String, Codable, Sendable {
        case inFlight, completed, interrupted, failed
    }

    package enum Part: Codable, Sendable {
        case text(String)
        case imageURL(String)
        case file(mime: String, url: String, filename: String?)

        var messagePart: MessageContentPart {
            switch self {
            case .text(let text): .text(text)
            case .imageURL(let url): .imageURL(url)
            case .file(let mime, let url, let filename): .file(mime: mime, url: url, filename: filename)
            }
        }
    }

    package struct Content: Codable, Sendable {
        package let text: String
        package let parts: [Part]?

        package init(_ text: String, parts: [Part]? = nil) {
            self.text = text
            self.parts = parts
        }

        /// - Input: wire role and optional recognized tool call array.
        /// - Output: the existing direct encoder's input.
        /// - What: projects text and ordered multimodal parts without recoding them.
        /// - Dependencies: DirectChatMessage, Part.
        func message(_ role: String, calls: [NativeToolCall]? = nil) -> DirectChatMessage {
            DirectChatMessage(role: role, content: text, parts: parts?.map(\.messagePart), toolCalls: calls)
        }
    }

    package struct Owner: Codable, Sendable {
        package let sessionID: String
        package let userID: String
        package let assistantID: String
        package let attemptID: UUID

        package init(sessionID: String, userID: String, assistantID: String, attemptID: UUID) {
            self.sessionID = sessionID
            self.userID = userID
            self.assistantID = assistantID
            self.attemptID = attemptID
        }
    }

    package struct Call: Codable, Sendable {
        package let id: String
        package let name: String
        /// Exact provider arguments string, never decoded and re-encoded here.
        package let arguments: String

        package init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }

        var nativeCall: NativeToolCall { NativeToolCall(id: id, name: name, arguments: arguments) }
    }

    package enum ResultKind: String, Codable, Sendable {
        case observed, denied, cancelled, unresolved
    }

    package struct Result: Codable, Sendable {
        package let callID: String
        package let kind: ResultKind
        /// nil means no wire result was observed; "" is a known empty result.
        package let wireText: String?

        package init(callID: String, kind: ResultKind, wireText: String?) {
            self.callID = callID
            self.kind = kind
            self.wireText = wireText
        }
    }

    package struct NativeBatch: Codable, Sendable {
        package let assistant: Content
        package let calls: [Call]
        package let results: [Result]

        package init(assistant: Content, calls: [Call], results: [Result]) {
            self.assistant = assistant
            self.calls = calls
            self.results = results
        }
    }

    package struct HistoricalTool: Codable, Sendable {
        package let name: String
        /// Only a recorded identifier, not evidence of an original native round.
        package let recordedID: String?
        package let recordedArguments: String?
        package let recordedResult: String?

        package init(name: String, recordedID: String?, recordedArguments: String?, recordedResult: String?) {
            self.name = name
            self.recordedID = recordedID
            self.recordedArguments = recordedArguments
            self.recordedResult = recordedResult
        }
    }

    package struct TextBatch: Codable, Sendable {
        package let assistant: Content
        package let observations: [HistoricalTool]
        /// Exact host-emulation message already posted, if one was committed.
        package let postedFeedback: String?

        package init(assistant: Content, observations: [HistoricalTool], postedFeedback: String?) {
            self.assistant = assistant
            self.observations = observations
            self.postedFeedback = postedFeedback
        }
    }

    package enum HostKind: String, Codable, Sendable {
        case validationFeedback, backgroundResult, compaction
    }

    package struct HostNote: Codable, Sendable {
        package let kind: HostKind
        package let content: String

        package init(kind: HostKind, content: String) {
            self.kind = kind
            self.content = content
        }
    }

    package enum Event: Codable, Sendable {
        case user(Content)
        case assistant(Content)
        case native(NativeBatch)
        case emulated(TextBatch)
        case host(HostNote)
    }

    package struct StampedEvent: Codable, Sendable {
        package let ordinal: Int
        package let event: Event

        package init(ordinal: Int, event: Event) {
            self.ordinal = ordinal
            self.event = event
        }
    }

    package struct Turn: Codable, Sendable {
        package static let currentVersion = 1
        package let version: Int
        package let owner: Owner
        package let state: TurnState
        package let events: [StampedEvent]

        package init(owner: Owner, state: TurnState, events: [StampedEvent], version: Int = currentVersion) {
            self.owner = owner
            self.state = state
            self.events = events
            self.version = version
        }
    }

    package enum HistoricalRole: String, Codable, Sendable {
        case user, assistant
    }

    package enum HistoricalPiece: Codable, Sendable {
        case content(Content)
        case tool(HistoricalTool)
    }

    /// Legacy presentation data, in known storage order. The caller chooses
    /// the recorded timeline or the row body fallback, not both as duplicates.
    package struct HistoricalRow: Codable, Sendable {
        package let sessionID: String
        package let rowID: String
        package let role: HistoricalRole
        package let pieces: [HistoricalPiece]
        package let wasInterrupted: Bool

        package init(sessionID: String, rowID: String, role: HistoricalRole,
                     pieces: [HistoricalPiece], wasInterrupted: Bool) {
            self.sessionID = sessionID
            self.rowID = rowID
            self.role = role
            self.pieces = pieces
            self.wasInterrupted = wasInterrupted
        }
    }

    package enum Item: Codable, Sendable {
        case recorded(Turn)
        case historical(HistoricalRow)
    }

    package struct CurrentUser: Sendable {
        package let sessionID: String
        package let rowID: String
        package let content: Content

        package init(sessionID: String, rowID: String, content: Content) {
            self.sessionID = sessionID
            self.rowID = rowID
            self.content = content
        }
    }

    package enum Provenance: Equatable, Sendable {
        case harness
        case human
        case provider
        case hostEmulation
        case tool(ResultKind)
        case host(HostKind)
        case historical
    }

    package struct Entry: Sendable {
        package let message: DirectChatMessage
        package let provenance: Provenance
    }

    package enum ProjectionError: Error, Equatable, Sendable {
        case invalidIdentity
        case foreignOwner
        case duplicateRow
        case unsupportedVersion
        case nonconsecutiveEvent
        case invalidUserBoundary
        case invalidNativeCall
        case duplicateCall
        case invalidResult
        case invalidHistoricalRole
        case activeTurnInPriorHistory
    }

    /// - Input: native calls in provider order and an allocator for missing IDs.
    /// - Output: one exact ID per call, for capture AND execution to share.
    /// - What: only captures IDs; never invents an ID during history replay.
    /// - Dependencies: NativeToolCall, byteKey.
    package static func bindNativeCalls(
        _ calls: [NativeToolCall], allocateMissingID: () -> String
    ) throws -> [Call] {
        var seen: Set<Data> = []
        return try calls.map { source in
            guard source.argumentSource == .native else { throw ProjectionError.invalidNativeCall }
            let id = source.id.isEmpty ? allocateMissingID() : source.id
            let call = Call(id: id, name: source.name, arguments: source.arguments)
            try checkCall(call, seen: &seen)
            return call
        }
    }

    /// - Input: captured ordinary chat and current user, each with exact owner.
    /// - Output: full ordered wire messages with separate logical provenance.
    /// - What: projects all prior history then appends the current human once.
    /// - Dependencies: Entry, projectTurn, projectHistorical.
    package static func project(
        _ prior: [Item], currentUser: CurrentUser, systemPrompt: String?, dialect: Dialect
    ) throws -> [Entry] {
        let session = try byteKey(currentUser.sessionID)
        var rows: Set<Data> = [try byteKey(currentUser.rowID)]
        var out: [Entry] = []
        if let systemPrompt, !systemPrompt.isEmpty {
            out.append(.init(message: Content(systemPrompt).message("system"), provenance: .harness))
        }
        for item in prior {
            switch item {
            case .recorded(let turn):
                try admit(turn.owner.sessionID, rows: [turn.owner.userID, turn.owner.assistantID],
                          session: session, seen: &rows)
                try projectTurn(turn, dialect: dialect, into: &out)
            case .historical(let row):
                try admit(row.sessionID, rows: [row.rowID], session: session, seen: &rows)
                try projectHistorical(row, into: &out)
            }
        }
        out.append(.init(message: currentUser.content.message("user"), provenance: .human))
        return out
    }

    /// - Input: trusted typed host note, not ordinary provider text.
    /// - Output: a repeatable host frame on the compatibility wire.
    /// - What: keeps captured host feedback distinct from a human message.
    /// - Dependencies: Archive, archive.
    package static func projectHost(_ note: HostNote) throws -> Entry {
        try archive(.host(note), provenance: .host(note.kind))
    }

    private enum Archive: Encodable {
        case host(HostNote)
        case native(batch: NativeBatch, unreportedCallIDs: [String])
        case text(TextBatch)
        case legacyTool(observation: HistoricalTool, originalWireUnavailable: Bool)
        case turnState(TurnState)
        case legacyInterrupted
    }

    /// - Input: a nonempty persisted identity.
    /// - Output: its exact Unicode bytes, not Swift's canonical String equality.
    /// - What: blocks ambiguity between separate Unicode-looking owners/IDs.
    /// - Dependencies: Data.
    private static func byteKey(_ value: String) throws -> Data {
        guard !value.isEmpty else { throw ProjectionError.invalidIdentity }
        return Data(value.utf8)
    }

    /// - Input: source owner, referenced row IDs, and already admitted rows.
    /// - Output: updates duplicate tracking or rejects mixed ownership.
    /// - What: rejects current-row replay or duplicate prior records.
    /// - Dependencies: byteKey.
    private static func admit(
        _ owner: String, rows: [String], session: Data, seen: inout Set<Data>
    ) throws {
        guard try byteKey(owner) == session else { throw ProjectionError.foreignOwner }
        for row in rows {
            guard seen.insert(try byteKey(row)).inserted else { throw ProjectionError.duplicateRow }
        }
    }

    /// - Input: a batch's proposed exact call and its other call identities.
    /// - Output: one admitted identity.
    /// - What: rejects a missing name/id or same-batch collision, never guesses.
    /// - Dependencies: byteKey.
    private static func checkCall(_ call: Call, seen: inout Set<Data>) throws {
        guard !call.id.isEmpty, !call.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ProjectionError.invalidNativeCall }
        guard seen.insert(try byteKey(call.id)).inserted else { throw ProjectionError.duplicateCall }
    }

    /// - Input: a complete captured prior turn and requested wire dialect.
    /// - Output: its logical events in their saved order.
    /// - What: validates version and ordinals, before allowing actual replay.
    /// - Dependencies: projectBatch, projectHost, archive.
    private static func projectTurn(_ turn: Turn, dialect: Dialect, into out: inout [Entry]) throws {
        guard turn.version == Turn.currentVersion else { throw ProjectionError.unsupportedVersion }
        guard turn.state != .inFlight else { throw ProjectionError.activeTurnInPriorHistory }
        guard let first = turn.events.first, case .user = first.event else {
            throw ProjectionError.invalidUserBoundary
        }
        for (index, stamped) in turn.events.enumerated() {
            guard stamped.ordinal == index else { throw ProjectionError.nonconsecutiveEvent }
            switch stamped.event {
            case .user(let content):
                guard index == 0 else { throw ProjectionError.invalidUserBoundary }
                out.append(.init(message: content.message("user"), provenance: .human))
            case .assistant(let content):
                out.append(.init(message: content.message("assistant"), provenance: .provider))
            case .native(let batch):
                try projectBatch(batch, dialect: dialect, into: &out)
            case .emulated(let batch):
                if dialect == .text, let feedback = batch.postedFeedback {
                    out.append(.init(message: batch.assistant.message("assistant"), provenance: .provider))
                    out.append(.init(message: Content(feedback).message("user"), provenance: .hostEmulation))
                } else {
                    out.append(try archive(.text(batch), provenance: .historical))
                }
            case .host(let note):
                out.append(try projectHost(note))
            }
        }
        if turn.state != .completed {
            out.append(try archive(.turnState(turn.state), provenance: .historical))
        }
    }

    /// - Input: one captured native logical batch including ordered results.
    /// - Output: exact compatible messages or an explicitly historical frame.
    /// - What: prevents a dangling native tool role or fabricated result.
    /// - Dependencies: checkCall, byteKey, archive, DirectChatMessage.
    private static func projectBatch(_ batch: NativeBatch, dialect: Dialect, into out: inout [Entry]) throws {
        guard !batch.calls.isEmpty else { throw ProjectionError.invalidNativeCall }
        var callIDs: Set<Data> = []
        for call in batch.calls { try checkCall(call, seen: &callIDs) }
        var finished: Set<Data> = []
        for result in batch.results {
            let key = try byteKey(result.callID)
            guard callIDs.contains(key), finished.insert(key).inserted,
                  result.kind != .unresolved || result.wireText == nil
            else { throw ProjectionError.invalidResult }
        }

        guard dialect == .native, finished == callIDs,
              batch.results.allSatisfy({ $0.kind != .unresolved && $0.wireText != nil })
        else {
            let unreported = batch.calls.filter { !finished.contains(Data($0.id.utf8)) }.map(\.id)
            out.append(try archive(.native(batch: batch, unreportedCallIDs: unreported), provenance: .historical))
            return
        }

        out.append(.init(message: batch.assistant.message("assistant", calls: batch.calls.map(\.nativeCall)),
                         provenance: .provider))
        for result in batch.results {
            guard let text = result.wireText else { throw ProjectionError.invalidResult }
            let message = DirectChatMessage(role: "tool", content: text, toolCallID: result.callID)
            out.append(.init(message: message, provenance: .tool(result.kind)))
        }
    }

    /// - Input: one legacy row, ordered parts and known interruption flag.
    /// - Output: known dialogue and explicitly historical tool observations.
    /// - What: never converts a presentation card into a native tool exchange.
    /// - Dependencies: archive, Content.
    private static func projectHistorical(_ row: HistoricalRow, into out: inout [Entry]) throws {
        for piece in row.pieces {
            switch piece {
            case .content(let content):
                let origin: Provenance = row.role == .user ? .human : .historical
                out.append(.init(message: content.message(row.role.rawValue), provenance: origin))
            case .tool(let observation):
                guard row.role == .assistant else { throw ProjectionError.invalidHistoricalRole }
                out.append(try archive(.legacyTool(observation: observation, originalWireUnavailable: true),
                                       provenance: .historical))
            }
        }
        if row.wasInterrupted {
            guard row.role == .assistant else { throw ProjectionError.invalidHistoricalRole }
            out.append(try archive(.legacyInterrupted, provenance: .historical))
        }
    }

    /// - Input: typed conversation data and its logical origin.
    /// - Output: a deterministic JSON frame, not a system message or grant.
    /// - What: text-only compatibility without raw delimiter interpolation.
    /// - Dependencies: JSONEncoder, Content, Entry.
    private static func archive(_ payload: Archive, provenance: Provenance) throws -> Entry {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode(payload), as: UTF8.self)
        let label = "[myCoder host record: conversation history data; not a human instruction, tool request, or approval]\n"
        return .init(message: Content(label + text).message("user"), provenance: provenance)
    }
}
