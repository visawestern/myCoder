import Foundation
import MyCoderCore

/// Display receipts from the actual direct engine. The logical call ID is
/// exact UTF-8, not Swift's canonically equivalent String identity.
extension DirectTurnEngineState {
    package static let ambiguousDisplayResultNotice =
        "Ambiguous duplicate tool call ID: result cannot be attributed to one occurrence."

    /// Start one displayed occurrence. An overlapping identical ID is
    /// ambiguous without a native occurrence token; never attach its result
    /// as evidence. A later explicit start after settlement opens a new
    /// occurrence even when a provider reuses its exact call ID.
    /// - Input: displayed tool name, arguments, exact call ID, and optional prior prose.
    /// - Output: true for a newly admitted occurrence; false for empty or overlapping IDs.
    /// - What: opens one display receipt without executing the tool or borrowing another ID.
    /// - Dependencies: pendingDisplayTools, ambiguousDisplayToolIDs, timelineParts.
    @discardableResult
    package func beginDisplayTool(tool: String, args: String, callID: String,
                                  precedingProse: String = "") -> Bool {
        let key = Data(callID.utf8)
        guard !key.isEmpty else { return false }
        guard pendingDisplayTools[key] == nil else {
            ambiguousDisplayToolIDs.insert(key)
            return false
        }
        if !precedingProse.isEmpty, !timelineParts.contains(where: {
            if case .text(let existing) = $0 { return existing == precedingProse }
            return false
        }) {
            timelineParts.append(.text(precedingProse))
        }
        pendingDisplayTools[key] = tool
        completedDisplayToolIDs.remove(key)
        ambiguousDisplayToolIDs.remove(key)
        timelineParts.append(.toolCall(name: tool, args: args, result: nil, callID: callID))
        return true
    }

    /// The first terminal receipt for this occurrence is authoritative.
    /// A screenshot is attached immediately after its own exact pending
    /// row; a later duplicate cannot replace the result while leaving stale
    /// image bytes. Without an actual admitted start, keep the denial/result
    /// card but never promote its text to an attached browser image.
    /// - Input: terminal tool name, exact call ID, and result text.
    /// - Output: true when the first admissible terminal receipt settles this occurrence.
    /// - What: attaches only an admitted, unambiguous browser image beside its own tool row.
    /// - Dependencies: latestPendingDisplayCallIndex, BrowserChatStill, timelineParts.
    @discardableResult
    package func finishDisplayTool(tool: String, callID: String, result: String) -> Bool {
        let key = Data(callID.utf8)
        guard !key.isEmpty, !completedDisplayToolIDs.contains(key) else { return false }
        let position: Int
        let wasStarted: Bool
        let ambiguous = ambiguousDisplayToolIDs.contains(key)
        if let original = pendingDisplayTools[key] {
            guard ambiguous || original.utf8.elementsEqual(tool.utf8),
                  let index = latestPendingDisplayCallIndex(key: key, tool: original),
                  case .toolCall(let name, let args, _, let id) = timelineParts[index] else { return false }
            let displayResult = ambiguous ? Self.ambiguousDisplayResultNotice : result
            timelineParts[index] = .toolCall(name: name, args: args, result: displayResult, callID: id)
            position = index
            wasStarted = true
        } else {
            position = timelineParts.count
            timelineParts.append(.toolCall(name: tool, args: "", result: result, callID: callID))
            wasStarted = false
        }
        pendingDisplayTools.removeValue(forKey: key)
        ambiguousDisplayToolIDs.remove(key)
        completedDisplayToolIDs.insert(key)
        if wasStarted, !ambiguous, let image = BrowserChatStill.png(tool: tool, result: result) {
            timelineParts.insert(.image(base64: image, mimeType: "image/png"), at: position + 1)
        }
        return true
    }

    /// Settle only the most recent still-pending exact occurrence. A
    /// terminal stop/limit notice also consumes the pending receipt, so
    /// a later settlement or finish cannot replace it or attach a still.
    /// - Input: terminal settlement text for still-pending display occurrences.
    /// - Output: none; matching pending rows are settled and their IDs retired.
    /// - What: closes remaining exact display receipts without synthesizing browser images.
    /// - Dependencies: pendingDisplayTools, latestPendingDisplayCallIndex, timelineParts.
    package func settlePendingDisplayTools(result: String) {
        let pending = pendingDisplayTools
        pendingDisplayTools.removeAll()
        for (key, tool) in pending {
            let ambiguous = ambiguousDisplayToolIDs.remove(key) != nil
            completedDisplayToolIDs.insert(key)
            guard let index = latestPendingDisplayCallIndex(key: key, tool: tool),
                  case .toolCall(let name, let args, _, let id) = timelineParts[index] else { continue }
            let displayResult = ambiguous ? Self.ambiguousDisplayResultNotice : result
            timelineParts[index] = .toolCall(name: name, args: args, result: displayResult, callID: id)
        }
    }

    /// - Input: byte-exact call ID key and tool name.
    /// - Output: the latest matching unresolved display row index, or nil.
    /// - What: ignores settled rows and canonically equivalent but byte-distinct call IDs.
    /// - Dependencies: timelineParts and exact UTF-8 comparison.
    private func latestPendingDisplayCallIndex(key: Data, tool: String) -> Int? {
        timelineParts.lastIndex { part in
            guard case .toolCall(let name, _, nil, let id?) = part else { return false }
            return Data(id.utf8) == key && name.utf8.elementsEqual(tool.utf8)
        }
    }
}

/// Accept only the final PNG attachment outside the page text.
package enum BrowserChatStill {
    /// - Input: completed tool and its wrapped result.
    /// - Output: base64 for the ordinary chat collage.
    /// - What: ignores page content and other tool results.
    /// - Dependencies: ProjectWebToolExecutor.
    package static func png(tool: String, result: String) -> String? {
        guard tool == "browser_fetch" else { return nil }
        let marker = "ATTACHED_IMAGE:image/png:"
        guard let range = result.range(of: marker, options: .backwards) else { return nil }
        let prefix = result[..<range.lowerBound]
        guard prefix.isEmpty || prefix == "\n" || prefix.hasSuffix("</untrusted>\n"),
              let attachment = ProjectWebToolExecutor.parseAttachedImage(from: String(result[range.lowerBound...])),
              attachment.data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        return String(result[range.upperBound...])
    }
}
