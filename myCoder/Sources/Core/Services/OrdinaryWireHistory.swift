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

    package enum CallSource: String, Codable, Sendable {
        case nativeProvider, emulatedText
    }

    package struct Call: Codable, Sendable {
        package let id: String
        package let name: String
        /// Exact provider arguments string, never decoded and re-encoded here.
        package let arguments: String
        package let source: CallSource

        package init(id: String, name: String, arguments: String, source: CallSource = .nativeProvider) {
            self.id = id
            self.name = name
            self.arguments = arguments
            self.source = source
        }

        package var nativeCall: NativeToolCall {
            NativeToolCall(id: id, name: name, arguments: arguments,
                           argumentSource: source == .nativeProvider ? .native : .emulated)
        }
    }

    package enum ResultKind: String, Codable, Sendable {
        case observed, denied, cachedReplay, repeatBlocked, cancelled, unresolved
    }

    package struct Result: Codable, Sendable {
        package let callID: String
        package let kind: ResultKind
        /// nil means no wire result was observed; "" is a known empty result.
        package let wireText: String?
        /// Host-only successful physical I/O proof, never part of a provider message.
        package let physicalRead: OrdinaryPhysicalReadReceipt?
        /// Host-only actual failed local read; never a success, freshness or retry permission.
        package let physicalReadFailure: OrdinaryPhysicalReadFailureReceipt?

        package init(callID: String, kind: ResultKind, wireText: String?,
                     physicalRead: OrdinaryPhysicalReadReceipt? = nil,
                     physicalReadFailure: OrdinaryPhysicalReadFailureReceipt? = nil) {
            self.callID = callID
            self.kind = kind
            self.wireText = wireText
            self.physicalRead = physicalRead
            self.physicalReadFailure = physicalReadFailure
        }
    }

    package struct NativeBatch: Codable, Sendable {
        package let assistant: Content
        package let calls: [Call]
        package let results: [Result]
        /// False: the host observed some outcomes, but no native batch was appended to the logical wire.
        package let wireWasAppended: Bool

        package init(assistant: Content, calls: [Call], results: [Result], wireWasAppended: Bool = true) {
            self.assistant = assistant
            self.calls = calls
            self.results = results
            self.wireWasAppended = wireWasAppended
        }
    }

    package struct HistoricalTool: Codable, Sendable {
        package let name: String?
        /// Only a recorded identifier, not evidence of an original native round.
        package let recordedID: String?
        package let recordedArguments: String?
        package let recordedResult: String?
        package let resultKind: ResultKind?
        package let physicalRead: OrdinaryPhysicalReadReceipt?
        package let physicalReadFailure: OrdinaryPhysicalReadFailureReceipt?

        package init(name: String?, recordedID: String?, recordedArguments: String?, recordedResult: String?,
                     resultKind: ResultKind? = nil, physicalRead: OrdinaryPhysicalReadReceipt? = nil,
                     physicalReadFailure: OrdinaryPhysicalReadFailureReceipt? = nil) {
            self.name = name
            self.recordedID = recordedID
            self.recordedArguments = recordedArguments
            self.recordedResult = recordedResult
            self.resultKind = resultKind
            self.physicalRead = physicalRead
            self.physicalReadFailure = physicalReadFailure
        }
    }

    package struct TextBatch: Codable, Sendable {
        package let assistant: Content
        package let observations: [HistoricalTool]
        /// Exact host-emulation feedback appended to the logical conversation, if committed.
        package let postedFeedback: String?

        package init(assistant: Content, observations: [HistoricalTool], postedFeedback: String?) {
            self.assistant = assistant
            self.observations = observations
            self.postedFeedback = postedFeedback
        }
    }

    package enum HostKind: String, Codable, Sendable {
        case validationFeedback, backgroundResult, compaction, outputContinuation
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
        case user, assistant, system
    }

    /// Evidence of a persisted but not wire-authenticated historical row
    /// or presentation part. It is never a human or system instruction.
    package struct StoredNote: Codable, Sendable {
        package enum Kind: String, Codable, Sendable {
            case unfinishedRow, unknownText, unknownImage, displayTextMismatch
            case assistantStoredImage, unplacedRowBody, archivedWireAttempt, unavailableWireAttempt
        }

        package let kind: Kind
        package let text: String?

        package init(kind: Kind, text: String?) {
            self.kind = kind
            self.text = text
        }
    }

    package enum HistoricalPiece: Codable, Sendable {
        case content(Content)
        case tool(HistoricalTool)
        case storedNote(StoredNote)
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
        try projectWithLayout(prior, currentUser: currentUser, systemPrompt: systemPrompt,
                              dialect: dialect).entries
    }

    /// - Input: trusted typed host note, not ordinary provider text.
    /// - Output: a repeatable host frame on the compatibility wire.
    /// - What: keeps captured host feedback distinct from a human message.
    /// - Dependencies: Archive, archive.
    package static func projectHost(_ note: HostNote) throws -> Entry {
        try archive(.host(note), provenance: .host(note.kind))
    }

}
