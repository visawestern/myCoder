import Foundation
import CryptoKit
import MyCoderCore
import MyCoderServicesExecution

/// Turn-local observations. Tool call IDs and intervening probes are not progress.
struct TurnProgressCritic {
    private struct Observation {
        let result: Data
        let count: Int
    }
    // Match the repeat cache: Swift String equality would alias distinct UTF-8 paths.
    private var history: [Data: Observation] = [:]
    private var batch = 0
    private var updates = Set<Data>()
    private var corrections = 0
    private var countedCorrectionInBatch = false
    var exhausted: Bool { corrections >= 3 }

    /// - Input: proposed call before approval and its provider response number.
    /// - Output: corrective feedback after three equivalent outcomes.
    /// - What: charge the correction budget once per response, not per call.
    /// - Dependencies: canonical tool identity.
    mutating func correction(for call: WebToolCall, iteration: Int) -> String? {
        let key = Data(ToolCallRepeatCache.key(for: call).utf8)
        if batch != iteration {
            batch = iteration
            updates.removeAll(keepingCapacity: true)
            countedCorrectionInBatch = false
        }
        let task = WebToolProtocolEmulator.canonicalized(call).name == "task_update"
        if task && !updates.insert(key).inserted {
            return "error: duplicate task_update in one response. Inspect the first result. Do not resubmit the same change."
        }
        guard let previous = history[key], previous.count >= 3 else { return nil }
        if !countedCorrectionInBatch {
            corrections += 1
            countedCorrectionInBatch = true
        }
        let guidance = task
            ? "Compare the task status with actual work. Verify the missing evidence before updating the plan. "
            : "Choose a different verification or fix the cause. "
        return "error: no progress. This operation returned the same outcome three times. Do not repeat it. "
            + "Identify the missing evidence or failed assumption. " + guidance
            + "If blocked, report the specific blocker and leave the task open."
    }

    /// - Input: completed tool and its real outcome.
    /// - Output: updated progress history.
    /// - What: retain failed milestones across different reads. A confirmed edit permits a fresh check.
    /// - Dependencies: ToolCallRepeatCache, WebEmulatedTool.
    mutating func observe(_ call: WebToolCall, outcome: TurnToolExecution) {
        guard outcome.disposition == .observed || outcome.cachedReplay else { return }
        let name = WebToolProtocolEmulator.canonicalized(call).name
        if ["write_file", "edit_file", "append_file", "task_update", "todo_write"].contains(name),
           !outcome.cachedReplay, outcome.text.hasPrefix("ok:"), !outcome.text.contains("NOT completed") {
            history.removeAll()
            corrections = 0
            return
        }
        guard outcome.text.hasPrefix("error:") || outcome.cachedReplay
            || ["list_dir", "read_file", "grep", "glob", "task_list", "todo_read", "run_command"].contains(name)
        else { return }
        let key = Data(ToolCallRepeatCache.key(for: call).utf8)
        let digest = Data(SHA256.hash(data: Data(outcome.text.utf8)))
        let previous = history[key]
        let count = previous?.result == digest ? (previous?.count ?? 0) + 1 : 1
        history[key] = Observation(result: digest, count: count)
    }
}
