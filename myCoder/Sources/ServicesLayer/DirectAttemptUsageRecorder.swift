import Foundation
import Synchronization
import MyCoderCore

/// One in-memory collector per active direct turn. The caller commits it in
/// the same guarded assistant mutation as the answer, never from a callback
/// that could outlive a retry or a chat switch.
package final class DirectAttemptUsageRecorder: Sendable {
    private let sessionID: Data
    private let assistantID: Data
    private let timestamp: Date
    private let source: RecordedLocalPreparationAttempts
    private let attempts: Mutex<[RecordedAPIAttempt]>

    /// - Input: active turn and its scene's message store.
    /// - Output: a collector scoped to the original feed, including a detached stream.
    /// - What: require byte-identical session keys even when Swift String equality folds them.
    /// - Dependencies: the existing feed only, without loading other conversations.
    @MainActor
    package convenience init?(turn: TurnPhaseCenter.Turn, store: MessageStore) {
        guard let key = turn.sessionID, let assistantID = turn.assistantID,
              let index = store.feeds.index(forKey: key),
              store.feeds[index].key.utf8.elementsEqual(key.utf8) else { return nil }
        let feed = store.feeds[index].value
        let candidates = [feed.messages, feed.detachedStreaming].joined().lazy.filter { $0.id == assistantID }
        self.init(sessionID: key, assistantID: assistantID, messages: Array(candidates.prefix(2)))
    }

    /// - Input: owner and currently loaded messages from precisely that feed.
    /// - Output: a new collector for one unambiguous assistant preparation.
    /// - What: refuse a missing owner, ambiguous row or unrecorded preparation.
    /// - Dependencies: Message and RecordedLocalPreparationAttempts.
    init?(sessionID: String?, assistantID: String, messages: [Message]) {
        guard let sessionID, !sessionID.isEmpty, !assistantID.isEmpty else { return nil }
        let matches = messages.lazy.filter { $0.id == assistantID }.prefix(2)
        guard matches.count == 1, let row = matches.first, row.role == .assistant,
              row.id.utf8.elementsEqual(assistantID.utf8),
              let source = row.recordedLocalPreparationAttempts, let observation = source.observations.last else { return nil }
        self.sessionID = Data(sessionID.utf8)
        self.assistantID = Data(assistantID.utf8)
        timestamp = row.timestamp
        self.source = source
        attempts = Mutex(observation.apiAttempts ?? [])
    }

    /// - Input: one finished HTTP operation and its own validated reports.
    /// - Output: latest bounded tail in the current collector.
    /// - What: never merge usage from reconnects, tool calls or provider switches.
    /// - Dependencies: Mutex, RecordedAPIAttempt.
    func finish(_ kind: RecordedAPIAttempt.Kind, startedAt: Date, outcome: RecordedAPIAttempt.Outcome,
                reports: [RecordedAPIAttempt.Report], finishedAt: Date = Date(), id: UUID = UUID()) {
        attempts.withLock { entries in
            let previous = entries.last?.ordinal ?? 0
            // Check before addition, including a restored boundary ordinal.
            guard previous >= 0, previous < Int.max - 1, finishedAt >= startedAt else { return }
            let ordinal = previous + 1
            if entries.count == RecordedAPIAttempt.historyLimit { entries.removeFirst() }
            entries.append(.init(ordinal: ordinal, kind: kind, startedAt: startedAt, finishedAt: finishedAt,
                                 outcome: outcome, reports: reports, id: id))
        }
    }

    /// - Input: the exact assistant and owning session admitted by the turn gate.
    /// - Output: updates the existing preparation metadata only for that owner.
    /// - What: changed preparation, late delivery or reuse of an ID cannot replace evidence.
    /// - Dependencies: the captured preparation and exact UTF-8 keys.
    package func commit(into row: inout Message, sessionID currentSession: String?) {
        guard let currentSession, Data(currentSession.utf8) == sessionID,
              row.role == .assistant, Data(row.id.utf8) == assistantID, row.timestamp == timestamp,
              row.recordedLocalPreparationAttempts == source, let current = source.observations.last else { return }
        let updated = current.recording(attempts.withLock { $0 })
        guard updated != current else { return }
        let observations = Array(source.observations.dropLast()) + [updated]
        row.recordedLocalPreparationAttempts = RecordedLocalPreparationAttempts(observations)
    }

    /// - Input: one HTTP request's completed, failed or interrupted read.
    /// - Output: separate observation for this dispatch, before any reconnect.
    /// - What: preserve explicit reports from that response only, even if the
    ///   stream ended early. A thrown read cannot certify a terminal response,
    ///   and a provider error frame cannot supply a report.
    /// - Dependencies: StreamAttemptBox and the existing wire parser.
    func finishStream(startedAt: Date, box: StreamAttemptBox, readCompletedNormally: Bool = true, id: UUID = UUID()) {
        let frames = box.usageFrames
        if readCompletedNormally, !Task.isCancelled, !box.reconnectRequested,
           let body = frames.plain, !body.isEmpty, box.httpFailure == nil {
            finishCompletion(startedAt: startedAt, responseBody: body, id: id)
            return
        }
        let outcome: RecordedAPIAttempt.Outcome
        if Task.isCancelled || box.reconnectRequested {
            outcome = .interrupted
        } else if box.httpFailure != nil || box.streamError != nil || !box.responded {
            outcome = .failed
        } else if !readCompletedNormally {
            outcome = .interrupted
        } else if box.sawDone || box.finishReason != nil {
            outcome = .response
        } else {
            outcome = .interrupted
        }
        let reports = frames.events.compactMap { RecordedAPIAttempt.Report(event: $0.payload, eventNumber: $0.number) }
        finish(.stream, startedAt: startedAt, outcome: outcome, reports: reports, id: id)
    }

    /// - Input: single non-streamed body or nil on HTTP/transport failure.
    /// - Output: one local observation independent of earlier failed SSE sends.
    /// - What: expose only explicit usage from a successful JSON response.
    /// - Dependencies: ChatCompletionChunk and strict report validation.
    func finishCompletion(startedAt: Date, responseBody: String?, id: UUID = UUID()) {
        let outcome: RecordedAPIAttempt.Outcome
        var reports: [RecordedAPIAttempt.Report] = []
        if Task.isCancelled {
            outcome = .interrupted
        } else if let body = responseBody, !body.isEmpty {
            do {
                let chunk = try ChatCompletionChunk.decode(Data(body.utf8))
                outcome = chunk.error == nil ? .response : .failed
                if let report = RecordedAPIAttempt.Report(event: body, eventNumber: 1) { reports = [report] }
            } catch {
                outcome = .failed
            }
        } else {
            outcome = .failed
        }
        finish(.completion, startedAt: startedAt, outcome: outcome, reports: reports, id: id)
    }
}
