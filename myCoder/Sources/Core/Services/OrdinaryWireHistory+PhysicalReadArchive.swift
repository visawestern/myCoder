import Foundation

extension OrdinaryWireHistory.Result {
    var providerArchiveView: Self { .init(callID: callID, kind: kind, wireText: wireText) }
}

extension OrdinaryWireHistory.HistoricalTool {
    var providerArchiveView: Self {
        .init(name: name, recordedID: recordedID, recordedArguments: recordedArguments,
              recordedResult: recordedResult, resultKind: resultKind)
    }
}

extension OrdinaryWireHistory.NativeBatch {
    var providerArchiveView: Self {
        .init(assistant: assistant, calls: calls, results: results.map(\.providerArchiveView),
              wireWasAppended: wireWasAppended)
    }
}

extension OrdinaryWireHistory.TextBatch {
    var providerArchiveView: Self {
        .init(assistant: assistant, observations: observations.map(\.providerArchiveView),
              postedFeedback: postedFeedback)
    }
}

extension OrdinaryWireHistory.Turn {
    /// Host-only physical success/failure receipt metadata stays in H05,
    /// never in a provider prompt, including superseded attempt archives.
    /// - Input: A saved ordinary-wire turn.
    /// - Output: Historical projection with physical proof metadata omitted.
    /// - What: Retain actual ordered events but strip host-only proof from provider-facing archives.
    /// - Dependencies: OrdinaryWireHistory.Result, HistoricalTool, NativeBatch, TextBatch.
    package func providerArchiveView() -> Self {
        let projected = events.map { entry in
            let event: OrdinaryWireHistory.Event
            switch entry.event {
            case .native(let batch): event = .native(batch.providerArchiveView)
            case .emulated(let batch): event = .emulated(batch.providerArchiveView)
            default: event = entry.event
            }
            return OrdinaryWireHistory.StampedEvent(ordinal: entry.ordinal, event: event)
        }
        return .init(owner: owner, state: state, events: projected, version: version)
    }
}
