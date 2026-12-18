import Foundation

import MyCoderCore
import MyCoderStorage
/// Checks a worker's diff before it is merged: the diff is bounded for the
/// prompt, the verifier must return a machine verdict, and anything unparsed
/// is a rejection (a merge never rides on a guess).
package enum WorktreeDiffVerificationLogic {

    package enum Decision: Equatable {
        case approved
        case rejected(String)
    }

    /// Large diffs are cut for the prompt; the verifier is told so it does not
    /// believe it saw everything.
    package static let maxDiffLength = 20_000

    /// - Input: a diff and a limit.
    /// - Output: the (possibly cut) text and whether it was cut.
    /// - What: cuts oversized diffs and flags it
    /// - Dependencies: maxDiffLength
    package static func boundedDiff(_ diff: String, limit: Int = maxDiffLength) -> (text: String, truncated: Bool) {
        guard diff.count > limit else { return (diff, false) }
        return (String(diff.prefix(limit)), true)
    }

    /// Prompt for the independent verifier sub-agent.
    /// - Input: task title, diff
    /// - Output: prompt
    /// - What: independent review with a verdict marker
    /// - Dependencies: boundedDiff
    package static func verificationPrompt(taskTitle: String, diff: String) -> String {
        let bounded = boundedDiff(diff)
        var lines = [
            "You are verifying a worker's change before it is merged.",
            "Task: \(taskTitle)",
            "The worker ran in an isolated worktree. Review the diff below for correctness, scope and missing call sites. Do not trust the worker's summary.",
        ]
        if bounded.truncated {
            lines.append("NOTE: the diff is truncated to \(maxDiffLength) characters; say so if that prevents a verdict.")
        }
        lines.append("Diff:")
        lines.append(bounded.text)
        lines.append("Finish with exactly one line: `VERDICT: PASS` or `VERDICT: FAIL: <reason>`")
        return lines.joined(separator: "\n")
    }

    /// - Input: the verifier's final text.
    /// - Output: approved only on an explicit PASS.
    /// - What: maps a verdict to approve/reject
    /// - Dependencies: ExpectedTaskVerificationLogic.verdict
    package static func decision(from verifierText: String) -> Decision {
        switch ExpectedTaskVerificationLogic.verdict(from: verifierText) {
        case .pass: return .approved
        case .fail(let reason): return .rejected(reason)
        }
    }
}
