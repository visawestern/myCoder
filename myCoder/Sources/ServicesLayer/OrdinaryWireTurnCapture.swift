import Foundation
import MyCoderCore

/// Optional per-attempt logical capture at the engine boundary.
/// The owner-supplied checkpoint must implement a durable exact-owner CAS.
/// The actor never reads a display feed or grants permission to replay a tool.
package actor OrdinaryWireTurnCapture {
    package enum CaptureError: Error, Equatable, Sendable {
        case invalidCurrentUser, invalidOwner, invalidState, duplicateCall, duplicateResult
        case invalidCall, unknownCall, invalidHostMessage, invalidBatchCommit
        /// Only a trusted owner gate before any reservation/SQL may throw this.
        case terminalAdmissionLostToStop
    }

    private struct Pending: Sendable {
        let ordinal: Int
        let style: TurnToolMessageStyle
        let assistant: OrdinaryWireHistory.Content
        let calls: [OrdinaryWireHistory.Call]
        var results: [Data: OrdinaryWireHistory.Result] = [:]
    }

    package struct Checkpoint: Sendable {
        /// nil is the exact initial claim; later writes must CAS this revision
        /// for the same owner+attempt. A failed/ambiguous write is not retried.
        package let previousRevision: Int?
        package let revision: Int
        package let turn: OrdinaryWireHistory.Turn
    }

    private let owner: OrdinaryWireHistory.Owner
    private let expectedUser: OrdinaryWireHistory.CurrentUser
    private let checkpoint: @Sendable (Checkpoint) async throws -> Void
    private let diagnostics: StreamDiagnostics.Sink?
    private var didEmitRepeatDiagnostic = false
    private var events: [OrdinaryWireHistory.StampedEvent] = []
    private var pending: Pending?
    private var state: OrdinaryWireHistory.TurnState = .inFlight
    private var saving = false
    private var checkpointFailed = false
    private var persistedRevision: Int?

    package init(owner: OrdinaryWireHistory.Owner, currentUser: OrdinaryWireHistory.CurrentUser,
                 diagnostics: StreamDiagnostics.Sink? = nil,
                 checkpoint: @escaping @Sendable (Checkpoint) async throws -> Void) {
        self.owner = owner
        self.expectedUser = currentUser
        self.diagnostics = diagnostics
        self.checkpoint = checkpoint
    }

    /// - Input: exact final human message in the initially authorized request.
    /// - Output: first durable snapshot, or a failure before transport dispatch.
    /// - What: one capture cannot be started twice or for an invalid owner.
    /// - Dependencies: DirectChatMessage, OrdinaryWireHistory.
    func start(_ message: DirectChatMessage?) async throws {
        guard events.isEmpty, state == .inFlight, !saving, !checkpointFailed else { throw CaptureError.invalidState }
        let ids = [owner.sessionID, owner.userID, owner.assistantID]
        guard ids.allSatisfy({ !$0.isEmpty }),
              Data(owner.userID.utf8) != Data(owner.assistantID.utf8),
              Data(owner.sessionID.utf8) == Data(expectedUser.sessionID.utf8),
              Data(owner.userID.utf8) == Data(expectedUser.rowID.utf8) else { throw CaptureError.invalidOwner }
        guard let message, message.role == "user",
              message.toolCalls == nil, message.toolCallID == nil else { throw CaptureError.invalidCurrentUser }
        let received = Self.content(message)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let receivedBytes = try encoder.encode(received)
        guard receivedBytes == (try encoder.encode(expectedUser.content)) else { throw CaptureError.invalidCurrentUser }
        append(.user(received))
        try await publish()
    }

    /// - Input: accepted assistant text appended to the engine's conversation.
    /// - Output: a checkpoint before a subsequent POST, never a UI delta.
    /// - What: records exactly the logical assistant event once.
    /// - Dependencies: OrdinaryWireHistory.Event, publish.
    func assistant(_ text: String) async throws {
        try requireActive()
        guard pending == nil else { throw CaptureError.invalidState }
        append(.assistant(.init(text)))
        try await publish()
    }

    /// - Input: host-produced correction or background result.
    /// - Output: the same typed frame persisted and appended to the live wire.
    /// - What: makes host messages distinguishable from a human new request.
    /// - Dependencies: OrdinaryWireHistory.projectHost, publish.
    func host(_ note: OrdinaryWireHistory.HostNote) async throws -> DirectChatMessage {
        try requireActive()
        try Task.checkCancellation()
        guard pending == nil else { throw CaptureError.invalidState }
        let entry = try OrdinaryWireHistory.projectHost(note)
        append(.host(note))
        try await publish()
        return entry.message
    }

    /// - Input: actual provider/parsing calls in the received batch order.
    /// - Output: the same calls with one stable ID shared by execution and wire.
    /// - What: checkpoints the admitted logical batch before approval/execution.
    /// - Dependencies: NativeToolCall, OrdinaryWireHistory.Call, publish.
    func beginBatch(_ calls: [NativeToolCall], assistant: String, style: TurnToolMessageStyle) async throws -> [NativeToolCall] {
        try requireActive()
        guard pending == nil, !calls.isEmpty else { throw CaptureError.invalidState }
        var seen: Set<Data> = []
        // The existing UI indexes tool cards by String equality. Refuse a
        // canonical-equivalent collision too until that consumer is byte-keyed.
        var seenUI: Set<String> = []
        let bound = try calls.map { source in
            let id = source.id.isEmpty ? UUID().uuidString : source.id
            guard !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw CaptureError.invalidCall }
            guard seen.insert(Data(id.utf8)).inserted, seenUI.insert(id).inserted else {
                throw CaptureError.duplicateCall
            }
            return OrdinaryWireHistory.Call(id: id, name: source.name, arguments: source.arguments,
                source: source.argumentSource == .native ? .nativeProvider : .emulatedText)
        }
        let opened = Pending(ordinal: events.count, style: style, assistant: .init(assistant), calls: bound)
        append(event(opened, wireAppended: false, feedback: nil))
        pending = opened
        try await publish()
        return bound.map(\.nativeCall)
    }

    /// - Input: a host-observed result or exact approval denial.
    /// - Output: pending batch checkpoint; absent results remain unknown.
    /// - What: captures physical outcome evidence before the next cancellation
    ///   check; never counts a returned result as proof that I/O happened.
    /// - Dependencies: OrdinaryWireHistory.Result, publish.
    func result(callID: String, kind: OrdinaryWireHistory.ResultKind, text: String) async throws {
        try await recordResult(callID: callID, kind: kind, text: text, physicalRead: nil, physicalReadFailure: nil)
    }

    /// Physical evidence is carried by this exact host outcome, never looked
    /// up by tool/path. Bind against the current pending call before CAS.
    /// - Input: exact pending call ID and host runtime outcome.
    /// - Output: the owner-bound logical result and optional verified physical read checkpoint.
    /// - What: bind the current observed result without inventing I/O evidence.
    /// - Dependencies: TurnToolExecution, OrdinaryPhysicalReadReceipt, recordResult.
    func result(callID: String, outcome: TurnToolExecution) async throws {
        let call = pending?.calls.first { Data($0.id.utf8) == Data(callID.utf8) }
        let proof: OrdinaryPhysicalReadReceipt?
        if let call, outcome.disposition == .observed, let observation = outcome.physicalReadObservation {
            proof = .verified(observation: observation, call: call.nativeCall, returnedText: outcome.text)
        } else { proof = nil }
        let failure: OrdinaryPhysicalReadFailureReceipt?
        if let call, outcome.disposition == .observed, let observation = outcome.physicalReadFailureObservation {
            failure = .verified(observation: observation, call: call.nativeCall, returnedText: outcome.text)
        } else { failure = nil }
        try await recordResult(callID: callID, kind: Self.kind(outcome), text: outcome.text,
                               physicalRead: proof, physicalReadFailure: failure)
    }

    /// - Input: admitted call ID, typed disposition, actual returned text and optional physical proof.
    /// - Output: one pending result and a successful owner revision checkpoint.
    /// - What: reject unknown/duplicate/unresolved results before updating this turn.
    /// - Dependencies: requireActive, replacePending, publish.
    private func recordResult(callID: String, kind: OrdinaryWireHistory.ResultKind, text: String,
                              physicalRead: OrdinaryPhysicalReadReceipt?,
                              physicalReadFailure: OrdinaryPhysicalReadFailureReceipt?) async throws {
        try requireActive()
        guard var batch = pending else { throw CaptureError.invalidState }
        let key = Data(callID.utf8)
        guard batch.calls.contains(where: { Data($0.id.utf8) == key }) else { throw CaptureError.unknownCall }
        guard kind != .unresolved else { throw CaptureError.invalidBatchCommit }
        guard batch.results[key] == nil else { throw CaptureError.duplicateResult }
        batch.results[key] = .init(callID: callID, kind: kind, wireText: text, physicalRead: physicalRead,
                                   physicalReadFailure: physicalReadFailure)
        pending = batch
        replacePending(batch, wireAppended: false, feedback: nil)
        try await publish()
    }

    /// - Input: actual emulation feedback (nil for native) appended to the engine.
    /// - Output: final logical batch checkpoint before the next provider POST.
    /// - What: a complete but unsent/interrupted group is NOT a native wire pair.
    /// - Dependencies: Pending, publish.
    func batchAppended(feedback: String?) async throws {
        try requireActive()
        guard let batch = pending, batch.results.count == batch.calls.count else { throw CaptureError.invalidBatchCommit }
        switch batch.style {
        case .native: guard feedback == nil else { throw CaptureError.invalidBatchCommit }
        case .text: guard feedback != nil else { throw CaptureError.invalidBatchCommit }
        }
        replacePending(batch, wireAppended: true, feedback: feedback)
        pending = nil
        try await publish()
    }

    /// - Input: terminal engine outcome, not a claim that a save succeeded.
    /// - Output: final snapshot or storage error.
    /// - What: preserves known partial outcomes and explicitly unknown remaining work.
    /// - Dependencies: OrdinaryWireHistory.TurnState, publish.
    func finish(_ state: OrdinaryWireHistory.TurnState) async throws {
        guard !events.isEmpty, self.state == .inFlight, state != .inFlight, !saving, !checkpointFailed else {
            throw CaptureError.invalidState
        }
        guard state != .completed || pending == nil else { throw CaptureError.invalidBatchCommit }
        if state == .completed { try Task.checkCancellation() }
        self.state = state
        do {
            try await publish()
        } catch CaptureError.terminalAdmissionLostToStop {
            // The owner gate, before SQL/reservation, proves the requested
            // terminal write never began. Only this typed refusal can clear
            // the sticky ambiguous-write guard and preserve the original CAS.
            guard state == .completed || state == .failed else { throw CaptureError.terminalAdmissionLostToStop }
            self.state = .inFlight
            checkpointFailed = false
            self.state = .interrupted
            try await publish()
            // Tell the engine this was Stop, not a normal completion or a
            // provider failure. A failed second write never gets retried.
            throw CaptureError.terminalAdmissionLostToStop
        }
    }

    /// - Input: this exact logical turn, including any pending interrupted batch.
    /// - Output: one content-free count for actual typed host suppression outcomes.
    /// - What: counts only unique admitted repeat-blocked calls, never cached replays
    ///   or provider/tool text. The local turn UUID is not a physical HTTP attempt ID.
    /// - Dependencies: captured native/emulated results and diagnostics sink.
    func emitRepeatDiagnostic() {
        guard !didEmitRepeatDiagnostic else { return }
        didEmitRepeatDiagnostic = true
        guard !events.isEmpty, let diagnostics, diagnostics.isEnabled() else { return }
        var count = 0
        for stamped in events {
            switch stamped.event {
            case .native(let batch):
                count += batch.results.filter { $0.kind == .repeatBlocked }.count
            case .emulated(let batch):
                count += batch.observations.filter { $0.resultKind == .repeatBlocked }.count
            default: break
            }
        }
        diagnostics.log("[ORDINARY_TURN] turn_attempt_id=\(owner.attemptID.uuidString.lowercased()) · repeat_blocked_count=\(count)")
    }

    /// - Input: assistant text and deterministic host correction (if any).
    /// - Output: appended conversation messages, exactly the captured wire.
    /// - What: leaves no-capture callers byte-for-byte as before.
    /// - Dependencies: host, assistant, DirectChatMessage.
    static func appendCorrection(assistant: String?, feedback: String,
                                 kind: OrdinaryWireHistory.HostKind = .validationFeedback,
                                 capture: OrdinaryWireTurnCapture?,
                                 to conversation: inout [DirectChatMessage]) async throws {
        if let assistant {
            conversation.append(DirectChatMessage(role: "assistant", content: assistant))
            try await capture?.assistant(assistant)
        }
        if let capture {
            try Task.checkCancellation()
            let message = try await capture.host(.init(kind: kind, content: feedback))
            conversation.append(message)
        } else {
            conversation.append(DirectChatMessage(role: "user", content: feedback))
        }
    }

    /// - Input: explicitly host-owned background messages.
    /// - Output: appended messages preserving order and fixed host provenance.
    /// - What: rejects unsupported non-text host inputs rather than fabricating wire history.
    /// - Dependencies: TurnIterationInput, host.
    static func appendBackground(_ input: TurnIterationInput, capture: OrdinaryWireTurnCapture?,
                                 to conversation: inout [DirectChatMessage]) async throws {
        guard let capture else {
            conversation.append(contentsOf: input.messages)
            return
        }
        for message in input.messages {
            guard message.role == "user", message.parts == nil, message.toolCalls == nil,
                  message.toolCallID == nil else { throw CaptureError.invalidHostMessage }
            let frame = try await capture.host(.init(kind: .backgroundResult, content: message.content))
            conversation.append(frame)
        }
    }

    /// - Input: collected prose before an assistant or batch checkpoint, and its capture.
    /// - Output: no-op while active, or a best-effort old-owner partial before Stop.
    /// - What: retains only the current observed response once before unwinding.
    /// - Dependencies: Task, assistant, exact-owner checkpoint.
    static func checkStop(retaining text: String, capture: OrdinaryWireTurnCapture?) async throws {
        guard Task.isCancelled else { return }
        if !text.isEmpty { try? await capture?.assistant(text) } // best-effort: keep original Stop; ambiguous writes stay sticky.
        throw CancellationError()
    }

    /// - Input: actual host outcome with typed repeat/cache evidence.
    /// - Output: its logical provenance, never inferred from result text.
    /// - What: does not claim a repeated/cached result was newly executed.
    /// - Dependencies: TurnToolExecution, OrdinaryWireHistory.ResultKind.
    static func kind(_ outcome: TurnToolExecution) -> OrdinaryWireHistory.ResultKind {
        switch outcome.disposition {
        case .repeatBlocked: return .repeatBlocked
        case .cachedReplay: return .cachedReplay
        case .denied: return .denied
        case .cancelled: return .cancelled
        case .observed: return .observed
        }
    }

    /// - Input: one exact DirectChatMessage.
    /// - Output: the same text and optional ordered typed wire parts.
    /// - What: preserve the provider-bound content without guessing or UI normalization.
    /// - Dependencies: DirectChatMessage, OrdinaryWireHistory.Content.
    private static func content(_ message: DirectChatMessage) -> OrdinaryWireHistory.Content {
        let parts: [OrdinaryWireHistory.Part]? = message.parts?.map { part in
            switch part {
            case .text(let text): .text(text)
            case .imageURL(let url): .imageURL(url)
            case .file(let mime, let url, let filename): .file(mime: mime, url: url, filename: filename)
            }
        }
        return .init(message.content, parts: parts)
    }

    /// - Input: current capture lifecycle and checkpoint status.
    /// - Output: return if active or an invalidState error.
    /// - What: prevent new mutations after terminal, concurrent or ambiguous checkpoint writes.
    /// - Dependencies: CaptureError, current state flags.
    private func requireActive() throws {
        guard !events.isEmpty, state == .inFlight, !saving, !checkpointFailed else { throw CaptureError.invalidState }
    }

    /// - Input: one accepted logical wire event.
    /// - Output: none; append to this turn at its next ordinal.
    /// - What: preserve logical order and contiguous event indexes.
    /// - Dependencies: OrdinaryWireHistory.StampedEvent.
    private func append(_ event: OrdinaryWireHistory.Event) {
        events.append(.init(ordinal: events.count, event: event))
    }

    /// - Input: already admitted batch, append state and actual text feedback.
    /// - Output: none; replace the batch at its original ordinal.
    /// - What: store progressing results without adding duplicate logical events.
    /// - Dependencies: Pending, event, events.
    private func replacePending(_ batch: Pending, wireAppended: Bool, feedback: String?) {
        events[batch.ordinal] = .init(ordinal: batch.ordinal,
            event: event(batch, wireAppended: wireAppended, feedback: feedback))
    }

    /// - Input: admitted batch and actual wire-appended status.
    /// - Output: typed native or emulated event in original call order.
    /// - What: represent unknown results and exact physical proof without re-executing work.
    /// - Dependencies: Pending, OrdinaryWireHistory.Event.
    private func event(_ batch: Pending, wireAppended: Bool, feedback: String?) -> OrdinaryWireHistory.Event {
        // The live engine serializes results in original call-array order,
        // not by whichever parallel read happens to finish first.
        let ordered = batch.calls.compactMap { batch.results[Data($0.id.utf8)] }
        switch batch.style {
        case .native:
            return .native(.init(assistant: batch.assistant, calls: batch.calls,
                                 results: ordered, wireWasAppended: wireAppended))
        case .text:
            let observations = batch.calls.map { call in
                let result = batch.results[Data(call.id.utf8)]
                return OrdinaryWireHistory.HistoricalTool(name: call.name, recordedID: call.id,
                    recordedArguments: call.arguments, recordedResult: result?.wireText, resultKind: result?.kind,
                    physicalRead: result?.physicalRead, physicalReadFailure: result?.physicalReadFailure)
            }
            return .emulated(.init(assistant: batch.assistant, observations: observations,
                                  postedFeedback: wireAppended ? feedback : nil))
        }
    }

    /// - Input: current owned event list, lifecycle and prior revision.
    /// - Output: one acknowledged exact-revision checkpoint or error.
    /// - What: serialize the durable write; hold further writes on ambiguous failure.
    /// - Dependencies: Checkpoint, checkpoint, persistedRevision.
    private func publish() async throws {
        // The engine alone serializes operations for this capture. The explicit
        // reentry guard also rejects another caller while the sink suspends.
        guard !saving, !checkpointFailed else { throw CaptureError.invalidState }
        let (revision, overflow) = (persistedRevision ?? -1).addingReportingOverflow(1)
        guard !overflow else { throw CaptureError.invalidState }
        saving = true
        defer { saving = false }
        do {
            try await checkpoint(.init(previousRevision: persistedRevision, revision: revision,
                turn: .init(owner: owner, state: state, events: events)))
            persistedRevision = revision
        } catch {
            // Transaction failure may be ambiguous. Do not issue another
            // write (even a terminal update) without an owner-aware recovery.
            checkpointFailed = true
            throw error
        }
    }
}

/// Only capture-enabled turns delay terminal presentation until the durable
/// terminal checkpoint is acknowledged. No source authority or DB access.
actor OrdinaryWireFinishBuffer {
    private var event: TurnEvent?

    /// - Input: actual terminal engine event.
    /// - Output: none; hold the terminal until successful durable capture.
    /// - What: keep presentation pending instead of signaling uncommitted success.
    /// - Dependencies: TurnEvent.
    func hold(_ event: TurnEvent) { self.event = event }

    /// - Input: held terminal event, if any.
    /// - Output: the event once and reset the buffer.
    /// - What: deliver the accepted terminal without repeating a terminal UI update.
    /// - Dependencies: TurnEvent.
    func take() -> TurnEvent? {
        defer { event = nil }
        return event
    }
}
