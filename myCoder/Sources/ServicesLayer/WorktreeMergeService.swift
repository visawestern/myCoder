import Foundation

import MyCoderCore
import MyCoderStorage
/// Outcome of merging one verified worker diff.
package enum WorktreeMergeResult: Equatable {
    case merged
    /// Applied, but the project has no detectable test runner to check it.
    case mergedWithoutTests(String)
    case conflict(String)
    case testsFailed(String)
    /// The reverse apply failed too: the checkout needs manual inspection.
    case rollbackFailed(String)
}

/// Applies verified worker diffs into the main checkout ONE AT A TIME, runs
/// the project's tests after each apply, and reverses the apply when they
/// fail. An actor because merges must never interleave.
package actor WorktreeMergeService {

    package enum TestOutcome: Equatable {
        case passed(String)
        case failed(String)
        case skipped(String)
    }

    package struct Dependencies: Sendable {

        package init(runGit: @escaping @Sendable (_ arguments: [String], _ directory: String) throws -> String, runTests: @escaping @Sendable (_ directory: String) async -> TestOutcome) {
            self.runGit = runGit
            self.runTests = runTests
        }
        /// Git command in a directory. The patch is passed as a file path
        /// argument, never through stdin.
        package let runGit: @Sendable (_ arguments: [String], _ directory: String) throws -> String
        /// Runs the project's tests in a directory.
        package let runTests: @Sendable (_ directory: String) async -> TestOutcome
    }

    private let dependencies: Dependencies

    package init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    /// Production dependencies: real git and the project's detected test
    /// runner (no runner → the merge is reported as unchecked, never "green").
    /// - Input: none
    /// - Output: dependencies
    /// - What: real git plus the detected test runner
    /// - Dependencies: GitRepository, TestRunnerDetector, ProjectShellRunner
    package static func productionDependencies() -> Dependencies {
        Dependencies(
            runGit: { arguments, directory in
                try GitRepository.run(arguments, in: directory)
            },
            runTests: { directory in
                guard let command = TestRunnerDetector.detect(in: directory) else {
                    return .skipped("no test runner detected")
                }
                let result = await Task.detached {
                    ProjectShellRunner.run(command: command,
                                           workingDirectory: directory,
                                           timeoutSeconds: 900)
                }.value
                return result.exitCode == 0
                    ? .passed(result.output)
                    : .failed(result.output)
            }
        )
    }

    ///   HEAD, check-applies it to the checkout, applies it, runs tests, and
    ///   reverses the apply on failure.
    /// - Input: the worker's worktree and the main checkout.
    /// - Output: the merge outcome.
    /// - What: stages everything in the worktree, takes the diff against
    /// - Dependencies: runGit, runTests, patch file
    package func merge(worktree: URL, into repoRoot: URL) async -> WorktreeMergeResult {
        // git writes the patch straight to the file: the runner trims its
        // output, which cut trailing blank context lines and made `git apply`
        // see a corrupt patch, and binary changes need `--binary`
        // (audit 2026-12-11, F23).
        let patchFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-merge-\(UUID().uuidString).patch")
        defer { try? FileManager.default.removeItem(at: patchFile) }
        do {
            _ = try dependencies.runGit(["add", "-A"], worktree.path)
            _ = try dependencies.runGit(
                ["diff", "--cached", "--binary", "--output=\(patchFile.path)", "HEAD"],
                worktree.path)
        } catch {
            return .conflict(errorText(error))
        }
        let patch = (try? Data(contentsOf: patchFile)) ?? Data()
        guard !String(decoding: patch, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .merged
        }

        do {
            _ = try dependencies.runGit(["apply", "--check", patchFile.path], repoRoot.path)
        } catch {
            return .conflict(errorText(error))
        }
        do {
            _ = try dependencies.runGit(["apply", patchFile.path], repoRoot.path)
        } catch {
            return .conflict(errorText(error))
        }

        switch await dependencies.runTests(repoRoot.path) {
        case .passed:
            return .merged
        case .skipped(let reason):
            return .mergedWithoutTests(reason)
        case .failed(let output):
            do {
                _ = try dependencies.runGit(["apply", "-R", patchFile.path], repoRoot.path)
                return .testsFailed(output)
            } catch {
                return .rollbackFailed(
                    "reverse apply failed (\(errorText(error))); tests said: \(output)")
            }
        }
    }

    /// - Input: error
    /// - Output: message
    /// - What: prefers the localized description
    /// - Dependencies: NSError
    private func errorText(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        let nsError = error as NSError
        if let description = nsError.userInfo[NSLocalizedDescriptionKey] as? String,
           !description.isEmpty {
            return description
        }
        return nsError.localizedDescription
    }
}
