/// Allowlisted labels for persisted Direct-stream diagnostics, not wire state.
package enum StreamFinishDiagnostic: String, Sendable {
    case stop
    case length
    case toolCalls = "tool_calls"
    case functionCall = "function_call"
    case contentFilter = "content_filter"
    case maxTokens = "max_tokens"
    case maxOutputTokens = "max_output_tokens"
    case endTurn = "end_turn"
    case stopSequence = "stop_sequence"
    case toolUse = "tool_use"
    case other

    /// - Input: provider value, never safe to interpolate directly.
    /// - Output: a fixed label; nil preserves a missing or empty value.
    /// - What: only recognized labels survive, before any log line is assembled.
    /// - Dependencies: RawRepresentable.
    package init?(providerValue: String?) {
        guard let providerValue, !providerValue.isEmpty else { return nil }
        guard providerValue.utf8.prefix(33).count <= 32 else {
            self = .other
            return
        }
        self = Self(rawValue: providerValue.lowercased()) ?? .other
    }

    package enum Phase: Sendable {
        case continuing
        case finished(noProgress: Bool)
    }

    /// - Input: raw provider label, phase and measured counts.
    /// - Output: a console line composed only of fixed labels and counts.
    /// - What: records progress without copying provider data into console history.
    /// - Dependencies: StreamFinishDiagnostic.
    package static func continuationLine(
        providerValue: String?, phase: Phase, count: Int, bytes: Int
    ) -> String {
        let label = StreamFinishDiagnostic(providerValue: providerValue)
        switch phase {
        case .continuing:
            return "finish=\((label ?? .length).rawValue) continuation=\(count) bytes=\(bytes)"
        case .finished(let noProgress):
            let suffix = noProgress ? " no-progress" : ""
            return "finish=\(label?.rawValue ?? "DONE") continuations=\(count) bytes=\(bytes)\(suffix)"
        }
    }
}
