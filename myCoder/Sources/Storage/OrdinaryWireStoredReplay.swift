import Foundation
import MyCoderCore

/// Native replay can replace the raw pair only if a completed capture and
/// the exact persisted terminal body agree. Interrupted/failed/damaged or
/// unplaced presentation data stays raw plus separately archived evidence.
enum OrdinaryWireStoredReplay {
    private typealias Wire = OrdinaryWireHistory

    private static let displayOnly = Set(["reasoning", "step_start", "step_finish", "route_info",
                                          "compiled_context", "orchestrator_note", "context_assembly"])

    /// - Input: exact raw persisted assistant and captured terminal ledger.
    /// - Output: true only when captured native history fully represents the raw presentation.
    /// - What: match complete text/tool evidence, including deterministic typed continuation output.
    /// - Dependencies: OrdinaryOutputDisplayLogic, OrdinaryToolTimelineArguments.
    static func canReplace(assistant: OrdinaryStoredHistoryEntry, ledger: OrdinaryRecordedWireLedger) -> Bool {
        guard ledger.turn.state == .completed, ledger.bodyRevision >= 0,
              assistant.record.isFinished,
              let last = ledger.turn.events.last, case .assistant(let final) = last.event
        else { return false }
        let terminal: String
        let prefixEnd: Int?
        if hasTerminalContinuation(ledger.turn.events) {
            guard let chain = terminalContinuation(ledger.turn.events)
            else { return false }
            terminal = chain.display
            prefixEnd = chain.startIndex
        } else {
            terminal = final.text
            prefixEnd = nil
        }
        guard equal(assistant.record.content, terminal) else { return false }
        var eventTexts = [String]()
        var tools = [Wire.HistoricalTool]()
        for entry in ledger.turn.events {
            switch entry.event {
            case .assistant(let text): eventTexts.append(text.text)
            case .native(let batch):
                eventTexts.append(batch.assistant.text)
                for (call, result) in zip(batch.calls, batch.results) {
                    guard equal(call.id, result.callID) else { return false }
                    tools.append(.init(name: call.name, recordedID: call.id, recordedArguments: call.arguments,
                                       recordedResult: result.wireText, resultKind: result.kind))
                }
            case .emulated(let batch):
                eventTexts.append(batch.assistant.text)
                tools.append(contentsOf: batch.observations)
            case .user, .host: break
            }
        }
        var renderedText = Data()
        var nextTool = 0
        for part in assistant.parts where !displayOnly.contains(part.type) {
            switch part.type {
            case "text":
                guard let text = part.content else { return false }
                renderedText.append(contentsOf: text.utf8)
            case "tool_call":
                // The raw timeline may omit presentation-only cards, but cannot
                // contribute a different observation or reverse recorded order.
                guard let index = tools.indices.dropFirst(nextTool).first(where: { i in
                    let tool = tools[i]
                    return optionalEqual(tool.recordedID, part.toolCallId)
                        && optionalEqual(tool.name, part.toolName)
                        && OrdinaryToolTimelineArguments.matches(tool: tool.name, raw: tool.recordedArguments, shown: part.toolArgs)
                        && optionalEqual(tool.recordedResult, part.toolResult)
                }) else { return false }
                nextTool = index + 1
            default: return false
            }
        }
        let capturedText = eventTexts.reduce(into: Data()) { $0.append(contentsOf: $1.utf8) }
        if renderedText.isEmpty || renderedText == capturedText || renderedText == Data(terminal.utf8) { return true }
        // Prior prose/tool rounds may precede the final continuation display.
        // Compare the exact captured prefix and the same stitched aggregate.
        guard let prefixEnd else { return false }
        let earlier = ledger.turn.events.prefix(prefixEnd).reduce(into: Data()) { bytes, entry in
            switch entry.event {
            case .assistant(let value): bytes.append(contentsOf: value.text.utf8)
            case .native(let value): bytes.append(contentsOf: value.assistant.text.utf8)
            case .emulated(let value): bytes.append(contentsOf: value.assistant.text.utf8)
            case .user, .host: break
            }
        }
        return renderedText == earlier + Data(terminal.utf8)
    }

    /// - Input: complete ordered captured turn events.
    /// - Output: whether the final raw answer directly follows the typed continuation marker.
    /// - What: distinguish a provable continuation from ordinary unrelated assistant events.
    /// - Dependencies: HostKind.outputContinuation.
    private static func hasTerminalContinuation(_ events: [Wire.StampedEvent]) -> Bool {
        guard events.count >= 3, case .host(let note) = events[events.count - 2].event
        else { return false }
        return note.kind == .outputContinuation
    }

    /// - Input: complete ordered captured turn events ending in a continuation.
    /// - Output: deterministic terminal aggregate and first fragment index, or nil.
    /// - What: replay only the exact contiguous assistant/typed-host alternating chain;
    ///   never reclassify other feedback or mutate any original wire text.
    /// - Dependencies: OrdinaryOutputDisplayLogic.State, ToolProtocolStripping.
    private static func terminalContinuation(_ events: [Wire.StampedEvent]) -> (display: String, startIndex: Int)? {
        var index = events.count - 1
        var fragments = [String]()
        while true {
            guard case .assistant(let content) = events[index].event,
                  content.parts?.isEmpty != false, !content.text.isEmpty else { return nil }
            fragments.append(content.text)
            guard index >= 1, case .host(let note) = events[index - 1].event,
                  note.kind == .outputContinuation else { break }
            guard index >= 2 else { return nil }
            index -= 2
        }
        guard fragments.count >= 2 else { return nil }
        var state = OrdinaryOutputDisplayLogic.State()
        var display = ""
        for (ordinal, raw) in fragments.reversed().enumerated() {
            let continuing = ordinal > 0
            let projected = state.project(raw, continuing: continuing)
            // The runtime holds a repeated/no-progress continuation rather
            // than finalizing it. Such evidence must remain historical raw.
            if continuing && projected.noProgress { return nil }
            display = projected.display
            state.remember(raw, continuing: continuing)
        }
        return (ToolProtocolStripping.visibleText(from: display), index)
    }

    /// - Input: two exact strings.
    /// - Output: byte-equality result.
    /// - What: avoid Unicode normalization when checking captured text.
    /// - Dependencies: UTF-8 sequence equality.
    private static func equal(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    /// - Input: two optional recorded strings.
    /// - Output: byte-exact match including nil versus empty distinction.
    /// - What: do not fabricate a missing recorded tool identity or result.
    /// - Dependencies: equal.
    private static func optionalEqual(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (.some(a), .some(b)): equal(a, b)
        default: false
        }
    }
}
