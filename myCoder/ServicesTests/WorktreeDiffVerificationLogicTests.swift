import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Worktree diff verification")
struct WorktreeDiffVerificationLogicTests {

    @Test("large diffs are cut and flagged")
    func bounded() {
        let short = WorktreeDiffVerificationLogic.boundedDiff("abc", limit: 10)
        #expect(short == (text: "abc", truncated: false))
        let long = WorktreeDiffVerificationLogic.boundedDiff(
            String(repeating: "x", count: 25), limit: 10)
        #expect(long.text.count == 10)
        #expect(long.truncated)
    }

    @Test("the prompt carries the task, the diff and the marker")
    func prompt() {
        let prompt = WorktreeDiffVerificationLogic.verificationPrompt(
            taskTitle: "Fix parser", diff: "+let x = 1")
        #expect(prompt.contains("Fix parser"))
        #expect(prompt.contains("+let x = 1"))
        #expect(prompt.contains("VERDICT: PASS"))
    }

    @Test("a truncated diff is disclosed in the prompt")
    func truncatedPrompt() {
        let prompt = WorktreeDiffVerificationLogic.verificationPrompt(
            taskTitle: "T", diff: String(repeating: "y", count: WorktreeDiffVerificationLogic.maxDiffLength + 5))
        #expect(prompt.contains("truncated"))
    }

    @Test("only an explicit PASS approves")
    func decision() {
        #expect(WorktreeDiffVerificationLogic.decision(from: "VERDICT: PASS") == .approved)
        #expect(WorktreeDiffVerificationLogic.decision(from: "VERDICT: FAIL: broke tests")
            == .rejected("broke tests"))
        #expect(WorktreeDiffVerificationLogic.decision(from: "looks fine")
            == .rejected("no verdict in the verifier answer"))
    }
}
