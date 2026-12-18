import Foundation

import MyCoderCore
import MyCoderStorage
/// One linked git worktree of a repository.
package struct WorktreeInfo: Equatable, Identifiable {
    package let path: String
    package let branch: String?
    package let head: String?

    package var id: String { path }
}

/// Creates, lists and removes isolated git worktrees for parallel workers.
///
/// Worktrees live under `<repo>/.mycoder/worktrees/` (already gitignored), one
/// directory per sanitized worker name. Every operation is a real git command
/// through the shared `GitRepository.run`; failures clean up after themselves
/// so a crashed create never leaves a half-registered worktree.
package enum WorktreeService {

    package enum WorktreeError: Error, Equatable, LocalizedError {
        case invalidRepository(String)
        case alreadyExists(String)
        case commandFailed(String)

        package var errorDescription: String? {
            switch self {
            case .invalidRepository(let path):
                return "Not a git repository: \(path)"
            case .alreadyExists(let path):
                return "Worktree already exists: \(path)"
            case .commandFailed(let message):
                return message
            }
        }
    }

    /// Injectable git runner: arguments, working directory → stdout.
    package typealias GitRunner = (_ arguments: [String], _ directory: String) throws -> String

    /// Directory of all worker worktrees inside a repository.
    package static let worktreesSubdirectory = ".mycoder/worktrees"
    package static let maxNameLength = 50

    ///   `-`, collapses repeats, trims separators, caps the length. A name
    ///   that sanitizes to nothing becomes `worker-<uuid prefix>`.
    /// - Input: any text (chat title, task title).
    /// - Output: a git- and filesystem-safe name, never empty.
    /// - What: keeps ASCII letters/digits/`._-`, replaces everything else with
    /// - Dependencies: CharacterSet
    package static func sanitizedName(_ raw: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in raw.unicodeScalars {
            let isAllowed = scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
            if isAllowed {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        if result.count > maxNameLength {
            result = String(result.prefix(maxNameLength))
        }
        return result.isEmpty ? "worker-\(UUID().uuidString.prefix(8))" : result
    }

    /// - Input: repoRoot
    /// - Output: directory
    /// - What: inside the repository, gitignored
    /// - Dependencies: worktreesSubdirectory
    package static func worktreesDirectory(repoRoot: URL) -> URL {
        repoRoot.appendingPathComponent(worktreesSubdirectory, isDirectory: true)
    }

    /// - Input: repoRoot, name
    /// - Output: path
    /// - What: sanitized name under the directory
    /// - Dependencies: sanitizedName, worktreesDirectory
    package static func worktreePath(repoRoot: URL, name: String) -> URL {
        worktreesDirectory(repoRoot: repoRoot)
            .appendingPathComponent(sanitizedName(name), isDirectory: true)
    }

    /// Runner to use: the injected one, or the shared git process runner.
    /// - Input: runner
    /// - Output: git runner
    /// - What: injected or the shared process runner
    /// - Dependencies: GitRepository.run
    private static func resolvedRunner(_ runner: GitRunner?) -> GitRunner {
        runner ?? { arguments, directory in
            try GitRepository.run(arguments, in: directory)
        }
    }

    ///   on a new branch `mycoder/<name>` from `baseBranch` (or HEAD). On any
    ///   git failure: prune the registry and delete a leftover empty
    ///   directory, then rethrow.
    /// - Input: repository root, worker name, optional base branch.
    /// - Output: path of the created worktree.
    /// - What: validates the repo, creates `<repo>/.mycoder/worktrees/<name>`
    /// - Dependencies: resolvedRunner, worktreePath, FileManager
    package static func create(repoRoot: URL,
                       name: String,
                       baseBranch: String? = nil,
                       runner: GitRunner? = nil) throws -> URL {
        let root = repoRoot.standardizedFileURL
        let fileManager = FileManager.default
        let run = resolvedRunner(runner)
        guard fileManager.fileExists(atPath: root.path),
              (try? run(["rev-parse", "--git-dir"], root.path)) != nil else {
            throw WorktreeError.invalidRepository(root.path)
        }

        let safeName = sanitizedName(name)
        // Canonical form up front (/private/var for /var): the same path is
        // used for the existence check, the git command and the caller.
        let path = worktreePath(repoRoot: root, name: safeName).resolvingSymlinksInPath()
        if fileManager.fileExists(atPath: path.path) {
            throw WorktreeError.alreadyExists(path.path)
        }
        try fileManager.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)

        let branch = "mycoder/\(safeName)"
        let base = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseArgument = (base?.isEmpty == false) ? base! : "HEAD"
        do {
            _ = try run(["worktree", "add", "-b", branch, path.path, baseArgument], root.path)
            return path
        } catch {
            // Never leave a half-registered worktree behind.
            _ = try? run(["worktree", "prune"], root.path)
            try? fileManager.removeItem(at: path)
            throw WorktreeError.commandFailed(
                (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    /// - Input: repository root.
    /// - Output: every worktree git knows about (the main checkout included).
    /// - What: parses porcelain output
    /// - Dependencies: resolvedRunner, parsePorcelain
    package static func list(repoRoot: URL, runner: GitRunner? = nil) throws -> [WorktreeInfo] {
        let run = resolvedRunner(runner)
        let output: String
        do {
            output = try run(["worktree", "list", "--porcelain"], repoRoot.path)
        } catch {
            throw WorktreeError.commandFailed(
                (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
        return parsePorcelain(output)
    }

    /// - Input: porcelain output of `git worktree list`.
    /// - Output: parsed worktrees in git order.
    /// - What: groups lines into worktrees
    /// - Dependencies: WorktreeInfo
    package static func parsePorcelain(_ output: String) -> [WorktreeInfo] {
        var result: [WorktreeInfo] = []
        var path: String?
        var branch: String?
        var head: String?

        /// - Input: none
        /// - Output: none
        /// - What: closes the current worktree block
        /// - Dependencies: path, branch, head
        func flush() {
            if let path {
                // git may print /var/... while callers hold /private/var/...:
                // canonicalise once so create and list are comparable.
                result.append(WorktreeInfo(
                    path: URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
                    branch: branch,
                    head: head
                ))
            }
            path = nil
            branch = nil
            head = nil
        }

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if text.hasPrefix("worktree ") {
                flush()
                path = String(text.dropFirst("worktree ".count))
            } else if text.hasPrefix("HEAD ") {
                head = String(text.dropFirst("HEAD ".count))
            } else if text.hasPrefix("branch ") {
                branch = String(text.dropFirst("branch ".count))
            } else if text.isEmpty {
                flush()
            }
        }
        flush()
        return result
    }

    /// - Input: repository root, worktree path, force flag.
    /// - Output: none; the worktree is gone from disk and from git.
    /// - What: refuses a dirty worktree unless `force`, exactly like git.
    ///   Then deletes the worker's own `mycoder/<name>` branch: left behind,
    ///   it made the next run of the same task fail on `worktree add -b`
    ///   (audit 2026-12-11, F24). Other branches are never touched.
    /// - Dependencies: resolvedRunner, list
    package static func remove(repoRoot: URL,
                       path: URL,
                       force: Bool = false,
                       runner: GitRunner? = nil) throws {
        let run = resolvedRunner(runner)
        let target = path.resolvingSymlinksInPath().standardizedFileURL.path
        let branch = (try? list(repoRoot: repoRoot, runner: runner))?
            .first { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().standardizedFileURL.path == target }?
            .branch
        var arguments = ["worktree", "remove"]
        if force { arguments.append("--force") }
        arguments.append(path.path)
        do {
            _ = try run(arguments, repoRoot.path)
        } catch {
            throw WorktreeError.commandFailed(
                (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
        if let branch, branch.hasPrefix("refs/heads/mycoder/") {
            _ = try? run(["branch", "-D", String(branch.dropFirst("refs/heads/".count))],
                         repoRoot.path)
        }
    }

    ///   diffs the index against HEAD. The caller must treat the result as a
    ///   patch string and keep its trailing newline before `git apply`.
    /// - Input: a worktree path.
    /// - Output: the unified diff of everything the worker changed there.
    /// - What: stages all changes (`add -A`) so new files are included, then
    /// - Dependencies: resolvedRunner
    package static func patch(worktreePath: URL, runner: GitRunner? = nil) throws -> String {
        let run = resolvedRunner(runner)
        _ = try run(["add", "-A"], worktreePath.path)
        return try run(["diff", "--cached", "HEAD"], worktreePath.path)
    }
}
