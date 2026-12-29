import Foundation

/// Deterministic presentation of already parsed tool arguments. The exact
/// native JSON stays in the durable wire ledger and in future provider input.
/// Timeline strings are only an independently reproducible display receipt.
package enum OrdinaryToolTimelineArguments {
    package static let fileTools: Set<String> = ["write_file", "append_file", "edit_file"]

    /// - Input: Typed string argument map from actual tool execution.
    /// - Output: Deterministic byte-ordered timeline string.
    /// - What: Use the same ordered UI projection for later exact ledger validation.
    /// - Dependencies: UTF-8 sort.
    package static func display(_ arguments: [String: String]) -> String {
        arguments.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .compactMap { key in arguments[key].map { "\(key)=\($0)" } }
            .joined(separator: " ")
    }

    /// Verify exact raw or a known deterministic projection of the raw
    /// ledger arguments. Unknown malformed arguments, redirected file paths
    /// and unmatched display evidence remain archival, not native replay.
    /// - Input: Raw captured argument string and exact shown timeline value.
    /// - Output: True only if exact raw or reproducible known presentation matches.
    /// - What: Keep actual raw arguments; never infer missing or redirected display from prose.
    /// - Dependencies: NativeToolCall.structuredArguments, display.
    package static func matches(tool: String?, raw: String?, shown: String?) -> Bool {
        switch (raw, shown) {
        case (nil, nil): return true
        case let (.some(raw), .some(shown)):
            if raw.utf8.elementsEqual(shown.utf8) { return true }
            guard let tool,
                  let structured = NativeToolCall(name: tool, arguments: raw).structuredArguments()
            else { return false }
            let arguments = structured.compactMapValues(\.argumentText)
            if fileTools.contains(tool) {
                guard let path = arguments["path"], !path.utf8.contains(0),
                      !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return false }
                // Only the same captured path. A redirected/omitted path
                // needs its own typed runtime proof; never infer it here.
                return NativeToolCall.jsonArguments(["path": path]).utf8.elementsEqual(shown.utf8)
            }
            return display(arguments).utf8.elementsEqual(shown.utf8)
        default: return false
        }
    }
}
