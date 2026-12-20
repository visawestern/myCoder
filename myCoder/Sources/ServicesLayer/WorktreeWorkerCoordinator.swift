import Foundation

import MyCoderCore
import MyCoderStorage
/// Runs one expected task as a write-capable worker inside an isolated git
/// worktree, verifies its diff, and merges it back. Behind the
/// `workerWorktreesEnabled` flag; every dependency is injected so each phase
/// is testable without git or a model.
@MainActor
package final class WorktreeWorkerCoordinator {

    package struct Dependencies {
        package var createWorktree: (_ repoRoot: URL, _ name: String) throws -> URL
        package var patch: (_ worktree: URL) throws -> String
        package var runSubagent: (_ context: SubagentRunner.Context,
                          _ description: String,
                          _ prompt: String) async -> (text: String, failed: Bool)
        package var merge: (_ worktree: URL, _ repoRoot: URL) async -> WorktreeMergeResult
        package var removeWorktree: (_ repoRoot: URL, _ worktree: URL) throws -> Void
        /// The card's cancel button marks the stored task cancelled.
        package var isCancelled: (_ taskID: UUID) -> Bool
    }

    package enum Outcome: Equatable {
        case merged
        /// Merged, but the project has no test runner to check it.
        case mergedWithoutTests(String)
        case notMerged(String)
    }

    /// Tools a worktree worker may use; the executor still bounds every path
    /// to the worktree through `WorkerAccessPolicy`.
    package static let workerTools: Set<String> = SubagentRunner.readOnlyTools.union([
        "write_file", "append_file", "edit_file", "apply_patch", "str_replace", "multi_edit",
        "run_command", "git_status", "git_diff", "git_log",
    ])

    package var dependencies: Dependencies

    /// - Input: хранилище ожидаемых задач приложения (nil — отмена с
    ///   карточки не видна: тесты подставляют свои зависимости).
    /// - Output: координатор с боевыми зависимостями.
    /// - What: один координатор на `AppEnvironment` (книга, п. 3.4).
    /// - Dependencies: `productionDependencies`.
    package init(tasks: ExpectedTaskStore? = nil) {
        dependencies = Self.productionDependencies(tasks: tasks)
    }

    /// Last merge started per repository root; the next one waits for it.
    private var mergeChains: [String: Task<WorktreeMergeResult, Never>] = [:]

    /// - Input: хранилище ожидаемых задач (отмена с карточки).
    /// - Output: dependencies
    /// - What: real git, sub-agents and the merge service
    /// - Dependencies: WorktreeService, SubagentRunner, WorktreeMergeService, ExpectedTaskStore
    package static func productionDependencies(tasks: ExpectedTaskStore?) -> Dependencies {
        Dependencies(
            createWorktree: { repoRoot, name in
                try WorktreeService.create(repoRoot: repoRoot, name: name)
            },
            patch: { worktree in
                try WorktreeService.patch(worktreePath: worktree)
            },
            runSubagent: { context, description, prompt in
                let child = SubagentRunner.makeChild(
                    description: description, prompt: prompt, context: context)
                let outcome = await SubagentRunner.runChild(
                    child, description: description, prompt: prompt, context: context)
                return (outcome.text, outcome.failed)
            },
            merge: { worktree, repoRoot in
                let service = WorktreeMergeService(
                    dependencies: WorktreeMergeService.productionDependencies())
                return await service.merge(worktree: worktree, into: repoRoot)
            },
            removeWorktree: { repoRoot, worktree in
                try WorktreeService.remove(repoRoot: repoRoot, path: worktree, force: true)
            },
            isCancelled: { taskID in
                tasks?.task(id: taskID)?.status == .cancelled
            }
        )
    }

    ///   worker prompt chosen by the orchestrator.
    ///   worktree) → diff → independent verify → merge → remove. Every exit
    ///   path removes the worktree; a cancel stops the pipeline after the
    ///   current phase (the worker itself is not aborted mid-flight).
    /// - Input: the task, the repository root, the parent context and the
    /// - Output: the pipeline outcome.
    /// - What: create worktree → worker (write tools, bounded to the
    /// - Dependencies: dependencies, WorktreeDiffVerificationLogic
    package func run(task: ExpectedTask,
             repoRoot: URL,
             context: SubagentRunner.Context,
             workerPrompt: String) async -> Outcome {
        let deps = dependencies
        let worktree: URL
        do {
            worktree = try deps.createWorktree(repoRoot, task.text)
        } catch {
            return .notMerged("worktree creation failed: \(error.localizedDescription)")
        }

        var workerContext = context
        workerContext.workingRoot = worktree.path
        workerContext.allowedTools = Self.workerTools

        let worker = await deps.runSubagent(
            workerContext, "Worktree worker: \(task.text)", workerPrompt)
        if worker.failed || deps.isCancelled(task.id) {
            try? deps.removeWorktree(repoRoot, worktree)
            return .notMerged(worker.failed
                ? "worker failed: \(String(worker.text.prefix(200)))"
                : "cancelled")
        }

        let diff: String
        do {
            diff = try deps.patch(worktree)
        } catch {
            try? deps.removeWorktree(repoRoot, worktree)
            return .notMerged("diff failed: \(error.localizedDescription)")
        }
        guard !diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try? deps.removeWorktree(repoRoot, worktree)
            return .notMerged("worker produced no changes")
        }

        let verification = await deps.runSubagent(
            context,
            "Verify diff: \(task.text)",
            WorktreeDiffVerificationLogic.verificationPrompt(taskTitle: task.text, diff: diff)
        )
        switch WorktreeDiffVerificationLogic.decision(from: verification.text) {
        case .rejected(let reason):
            try? deps.removeWorktree(repoRoot, worktree)
            return .notMerged("diff rejected: \(reason)")
        case .approved:
            break
        }

        if deps.isCancelled(task.id) {
            try? deps.removeWorktree(repoRoot, worktree)
            return .notMerged("cancelled before merge")
        }

        let mergeResult = await serializedMerge(repoRoot: repoRoot) {
            await deps.merge(worktree, repoRoot)
        }
        try? deps.removeWorktree(repoRoot, worktree)
        switch mergeResult {
        case .merged:
            return .merged
        case .mergedWithoutTests(let note):
            return .mergedWithoutTests(note)
        case .conflict(let reason):
            return .notMerged("merge conflict: \(reason)")
        case .testsFailed(let output):
            let preview = SecretRedactor.redact(output).prefix(300)
            return .notMerged("tests failed: \(preview)")
        case .rollbackFailed(let reason):
            return .notMerged("rollback failed: \(reason)")
        }
    }

    /// - Input: the repository root and the merge to run.
    /// - Output: that merge's result.
    /// - What: merges into one checkout run strictly one after another, from
    ///   `apply --check` through tests and rollback. Workers run in parallel
    ///   tasks, and a new merge actor per call did not serialize anything:
    ///   worker A's tests ran with worker B's patch applied (audit
    ///   2026-12-11, F09).
    /// - Dependencies: `mergeChains`.
    package func serializedMerge(repoRoot: URL,
                         _ operation: @escaping () async -> WorktreeMergeResult) async -> WorktreeMergeResult {
        let key = repoRoot.standardizedFileURL.path
        let previous = mergeChains[key]
        let next = Task { @MainActor in
            _ = await previous?.value
            return await operation()
        }
        mergeChains[key] = next
        let result = await next.value
        if mergeChains[key] == next { mergeChains[key] = nil }
        return result
    }
}
