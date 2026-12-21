import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Worktree worker coordinator", .serialized)
struct WorktreeWorkerCoordinatorTests {

    private final class Recorder {
        var created: [URL] = []
        var removed: [URL] = []
        var merged: [URL] = []
        var contexts: [SubagentRunner.Context] = []
        var prompts: [String] = []
        var patch = "+let x = 1\n"
        var workerResult: (text: String, failed: Bool) = ("done", false)
        var verifyText = "VERDICT: PASS"
        var mergeResult: WorktreeMergeResult = .merged
        var createError: Error?
        var cancelled = false
    }

    private func dependencies(_ recorder: Recorder) -> WorktreeWorkerCoordinator.Dependencies {
        WorktreeWorkerCoordinator.Dependencies(
            createWorktree: { repo, name in
                if let error = recorder.createError { throw error }
                let url = repo.appendingPathComponent("wt-\(name)")
                recorder.created.append(url)
                return url
            },
            patch: { _ in recorder.patch },
            runSubagent: { context, _, prompt in
                recorder.contexts.append(context)
                recorder.prompts.append(prompt)
                if prompt.contains("VERDICT") { return (recorder.verifyText, false) }
                return recorder.workerResult
            },
            merge: { worktree, _ in
                recorder.merged.append(worktree)
                return recorder.mergeResult
            },
            removeWorktree: { _, worktree in recorder.removed.append(worktree) },
            isCancelled: { _ in recorder.cancelled }
        )
    }

    private func task() -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: "Fix parser")
    }

    private func context() -> SubagentRunner.Context {
        SubagentRunner.Context(
            parentSessionID: "s1", projectKey: "p1", directory: "/tmp/p1",
            projectRoot: "/tmp/p1", transport: .unsupported(reason: "test"))
    }

    private func run(_ recorder: Recorder) async -> WorktreeWorkerCoordinator.Outcome {
        let coordinator = WorktreeWorkerCoordinator()
        coordinator.dependencies = dependencies(recorder)
        return await coordinator.run(
            task: task(), repoRoot: URL(fileURLWithPath: "/tmp/repo"),
            context: context(), workerPrompt: "do it")
    }

    @Test("a verified diff is merged and the worktree removed")
    func happyPath() async {
        let recorder = Recorder()
        #expect(await run(recorder) == .merged)
        #expect(recorder.created.count == 1)
        #expect(recorder.merged == recorder.created)
        #expect(recorder.removed == recorder.created)
        // The worker gets the worktree root and write tools; the verifier
        // keeps the parent read-only context.
        #expect(recorder.contexts.first?.workingRoot == recorder.created.first?.path)
        #expect(recorder.contexts.first?.allowedTools.contains("write_file") == true)
        #expect(recorder.contexts.last?.workingRoot == nil)
    }

    @Test("a failed worktree creation stops before anything runs")
    func createFails() async {
        let recorder = Recorder()
        recorder.createError = NSError(domain: "git", code: 1)
        guard case .notMerged = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(recorder.merged.isEmpty)
        #expect(recorder.prompts.isEmpty)
    }

    @Test("a failed worker is cleaned up and never merged")
    func workerFails() async {
        let recorder = Recorder()
        recorder.workerResult = ("error: provider down", true)
        guard case .notMerged(let reason) = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(reason.contains("worker failed"))
        #expect(recorder.merged.isEmpty)
        #expect(recorder.removed.count == 1)
    }

    @Test("an empty diff is not merged")
    func emptyDiff() async {
        let recorder = Recorder()
        recorder.patch = "  \n"
        guard case .notMerged(let reason) = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(reason.contains("no changes"))
        #expect(recorder.merged.isEmpty)
        #expect(recorder.removed.count == 1)
    }

    @Test("a rejected diff is not merged")
    func rejectedDiff() async {
        let recorder = Recorder()
        recorder.verifyText = "VERDICT: FAIL: wrong scope"
        guard case .notMerged(let reason) = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(reason.contains("wrong scope"))
        #expect(recorder.merged.isEmpty)
        #expect(recorder.removed.count == 1)
    }

    @Test("a cancel stops before merge")
    func cancelled() async {
        let recorder = Recorder()
        recorder.cancelled = true
        guard case .notMerged(let reason) = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(reason == "cancelled")
        #expect(recorder.merged.isEmpty)
    }

    @Test("Test output is masked before the failure preview is shortened", arguments: [false, true])
    func failurePreviewMasksKnownMarker(longOutput: Bool) async {
        let marker = "fixture-worktree-check-output-marker"
        SecretRedactor.register(marker)
        let line = "Проверка fixture ✓\n"
        let before = longOutput ? String(repeating: line, count: 15) : line
        let after = "\nExpected and observed values differ."
        let captured = before + marker + after
        let recorder = Recorder()
        recorder.mergeResult = .testsFailed(captured)

        guard case .notMerged(let reason) = await run(recorder) else {
            Issue.record("expected notMerged")
            return
        }
        let preview = String((before + SecretRedactor.mask(marker) + after).prefix(300))
        #expect(reason == "tests failed: " + preview)
        #expect(reason.count <= 300 + "tests failed: ".count)
        #expect(!reason.contains(marker))
        #expect(recorder.removed == recorder.created)
    }

    @Test("merge outcomes map to honest results")
    func mergeOutcomes() async {
        let withoutTests = Recorder()
        withoutTests.mergeResult = .mergedWithoutTests("no test runner detected")
        #expect(await run(withoutTests) == .mergedWithoutTests("no test runner detected"))

        let redTests = Recorder()
        redTests.mergeResult = .testsFailed("2 failed")
        guard case .notMerged(let reason) = await run(redTests) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(reason.contains("tests failed"))

        let conflict = Recorder()
        conflict.mergeResult = .conflict("overlap")
        guard case .notMerged(let conflictReason) = await run(conflict) else {
            Issue.record("expected notMerged")
            return
        }
        #expect(conflictReason.contains("merge conflict"))
    }
}
