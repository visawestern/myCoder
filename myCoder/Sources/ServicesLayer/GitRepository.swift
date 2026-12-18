import Foundation

import MyCoderCore
import MyCoderStorage
package enum GitCommandError: Error, LocalizedError, Equatable {
    case notARepository
    case emptyCommitMessage
    case commandFailed(String)

    package var errorDescription: String? {
        switch self {
        case .notARepository:
            return "Not a git repository"
        case .emptyCommitMessage:
            return "Commit message cannot be empty"
        case .commandFailed(let message):
            return message
        }
    }
}

package struct GitLocalFileChange: Equatable {
    package let path: String
    package let status: String
    package let additions: Int
    package let deletions: Int

    package init(path: String, status: String, additions: Int, deletions: Int) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
    }

}

package struct GitOperationResult: Equatable {
    package let success: Bool
    package let output: String

    package init(success: Bool, output: String) {
        self.success = success
        self.output = output
    }

}

package struct GitRepository {

    /// - Input: `path`.
    /// - Output: корень репозитория с разрешёнными симлинками.
    /// - What: trim, `rev-parse --show-toplevel`; пустой путь/не-репо → ошибка.
    /// - Dependencies: `run`, `normalizePath`, `GitCommandError`.
    package static func repositoryRoot(for path: String) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitCommandError.notARepository }
        do {
            let root = try run(["rev-parse", "--show-toplevel"], in: trimmed)
            return normalizePath(root)
        } catch GitCommandError.commandFailed {
            throw GitCommandError.notARepository
        }
    }

    /// - Input: `repoPath`.
    /// - Output: имя текущей ветки; `main` при ошибке.
    /// - What: `rev-parse --abbrev-ref HEAD`.
    /// - Dependencies: `run`.
    package static func currentBranch(in repoPath: String) -> String {
        (try? run(["rev-parse", "--abbrev-ref", "HEAD"], in: repoPath)) ?? "main"
    }

    /// - Input: `repoPath`.
    /// - Output: имена веток.
    /// - What: `git branch` и разбор строк.
    /// - Dependencies: `run`.
    package static func branches(in repoPath: String) throws -> [String] {
        let output = try run(["branch", "--format=%(refname:short)"], in: repoPath)
        return output
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// - Input: ветка и путь.
    /// - Output: успешный результат с выводом git.
    /// - What: `git checkout`.
    /// - Dependencies: `run`, `GitOperationResult`.
    package static func checkout(branch: String, in repoPath: String) throws -> GitOperationResult {
        let output = try run(["checkout", branch], in: repoPath)
        return GitOperationResult(success: true, output: output)
    }

    /// - Input: путь и предел файлов для numstat.
    /// - Output: локальные изменения файлов.
    /// - What: разбирает porcelain и добавляет numstat-строки, пропуская слишком большой numstat.
    /// - Dependencies: `run`, `parseStatusLine`, `parseNumstatLine`, `GitLocalFileChange`.
    package static func workingTreeChanges(in repoPath: String, maxNumstatFiles: Int = 150) throws -> [GitLocalFileChange] {
        let porcelain = try run(["status", "--porcelain"], in: repoPath)
        guard !porcelain.isEmpty else { return [] }

        let statusLines = porcelain.split(separator: "\n")
        let skipNumstat = statusLines.count > maxNumstatFiles

        var numstat: [String: (add: Int, del: Int)] = [:]
        if !skipNumstat {
            for line in try run(["diff", "--numstat"], in: repoPath).split(separator: "\n") {
                parseNumstatLine(String(line), into: &numstat)
            }
            for line in try run(["diff", "--cached", "--numstat"], in: repoPath).split(separator: "\n") {
                parseNumstatLine(String(line), into: &numstat)
            }
        }

        var changes: [GitLocalFileChange] = []
        for line in statusLines {
            let entry = String(line)
            guard let parsed = parseStatusLine(entry) else { continue }
            let codes = parsed.codes
            var filePath = parsed.path
            if filePath.contains(" -> ") {
                filePath = String(filePath.split(separator: " -> ").last ?? "")
            }
            let stats = numstat[filePath] ?? (0, 0)
            let status = mapPorcelainStatus(codes)
            var additions = stats.add
            let deletions = stats.del
            if status == "modified" && additions == 0 && deletions == 0 {
                additions = 1
            }
            if status == "added" && additions == 0 {
                additions = 1
            }
            changes.append(
                GitLocalFileChange(
                    path: filePath,
                    status: status,
                    additions: additions,
                    deletions: stats.del
                )
            )
        }
        return changes.sorted { $0.path < $1.path }
    }

    /// - Input: путь и сообщение.
    /// - Output: успешный результат коммита.
    /// - What: `add -A` и commit; пустое сообщение → ошибка.
    /// - Dependencies: `run`, `GitCommandError.emptyCommitMessage`.
    package static func commitAll(in repoPath: String, message: String) throws -> GitOperationResult {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitCommandError.emptyCommitMessage }
        _ = try run(["add", "-A"], in: repoPath)
        let output = try run(["commit", "-m", trimmed], in: repoPath)
        return GitOperationResult(success: true, output: output)
    }

    /// - Input: `repoPath`.
    /// - Output: имена remote-ов.
    /// - What: `git remote` и разбор строк.
    /// - Dependencies: `run`.
    package static func remotes(in repoPath: String) throws -> [String] {
        let output = try run(["remote"], in: repoPath)
        return output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// - Input: `repoPath`.
    /// - Output: true, если у ветки есть upstream.
    /// - What: `rev-parse --symbolic-full-name @{upstream}`.
    /// - Dependencies: `run`.
    package static func hasUpstream(in repoPath: String) -> Bool {
        (try? run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], in: repoPath)) != nil
    }

    /// - Input: флаг upstream, ветка, remote.
    /// - Output: аргументы push.
    /// - What: с upstream просто push, иначе с `--set-upstream`.
    /// - Dependencies: нет.
    package static func pushArguments(hasUpstream: Bool, branch: String, remote: String = "origin") -> [String] {
        hasUpstream ? ["push"] : ["push", "--set-upstream", remote, branch]
    }

    /// - Input: `repoPath`.
    /// - Output: успешный результат push.
    /// - What: определяет ветку и upstream и запускает push.
    /// - Dependencies: `currentBranch`, `hasUpstream`, `pushArguments`, `run`.
    package static func push(in repoPath: String) throws -> GitOperationResult {
        let branch = currentBranch(in: repoPath)
        let arguments = pushArguments(hasUpstream: hasUpstream(in: repoPath), branch: branch)
        let output = try run(arguments, in: repoPath)
        return GitOperationResult(success: true, output: output)
    }

    /// - Input: локальные изменения.
    /// - Output: VCS-диффы.
    /// - What: маппит поля изменения в `MimoVcsFileDiff`.
    /// - Dependencies: `GitLocalFileChange`, `MimoVcsFileDiff`.
    package static func toVcsFileDiffs(_ changes: [GitLocalFileChange]) -> [MimoVcsFileDiff] {
        changes.map {
            MimoVcsFileDiff(
                path: $0.path,
                status: $0.status,
                additions: $0.additions,
                deletions: $0.deletions
            )
        }
    }

    @discardableResult
    /// - Input: аргументы git, каталог, таймаут.
    /// - Output: stdout команды.
    /// - What: запускает `/usr/bin/git` через bounded runner и превращает сбой/таймаут в ошибку.
    /// - Dependencies: `BoundedProcessRunner`, `GitCommandError`.
    package static func run(_ arguments: [String], in directory: String, timeout: TimeInterval = 20) throws -> String {
        let r = BoundedProcessRunner.run(executable: "/usr/bin/git",
                                         arguments: arguments,
                                         workingDirectory: directory,
                                         timeout: timeout)
        if let launchError = r.launchError { throw GitCommandError.commandFailed(launchError) }
        if r.timedOut { throw GitCommandError.commandFailed("Git command timed out") }
        guard r.exitCode == 0 else {
            let message = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitCommandError.commandFailed(message.isEmpty ? fallback : message)
        }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: путь.
    /// - Output: путь с разрешёнными симлинками.
    /// - What: `resolvingSymlinksInPath`.
    /// - Dependencies: Foundation.
    package static func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// - Input: строка numstat и накопитель.
    /// - Output: нет (обновляет словарь add/del по пути).
    /// - What: разбирает табы, `-` считает нулём.
    /// - Dependencies: нет.
    private static func parseNumstatLine(_ line: String, into numstat: inout [String: (add: Int, del: Int)]) {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return }
        let addToken = String(parts[0])
        let delToken = String(parts[1])
        let add = addToken == "-" ? 0 : (Int(addToken) ?? 0)
        let del = delToken == "-" ? 0 : (Int(delToken) ?? 0)
        let path = String(parts[2])
        let existing = numstat[path] ?? (0, 0)
        numstat[path] = (existing.add + add, existing.del + del)
    }

    /// - Input: строка porcelain.
    /// - Output: коды и путь или nil для короткой строки.
    /// - What: отбрасывает ведущий пробел и разбирает формат `XY path`.
    /// - Dependencies: нет.
    private static func parseStatusLine(_ entry: String) -> (codes: Substring, path: String)? {
        guard entry.count >= 3 else { return nil }

        if entry.count >= 4 {
            let thirdIndex = entry.index(entry.startIndex, offsetBy: 2)
            if entry[thirdIndex] == " " {
                let pathStart = entry.index(after: thirdIndex)
                let path = String(entry[pathStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (entry.prefix(2), path)
            }
        }

        guard let space = entry.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let path = String(entry[entry.index(after: space)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (entry[..<space], path)
    }

    /// - Input: коды porcelain.
    /// - Output: `added`/`deleted`/`modified`/…
    /// - What: маппит X/Y-коды git в человекочитаемый статус.
    /// - Dependencies: нет.
    private static func mapPorcelainStatus(_ codes: Substring) -> String {
        let normalized = codes.trimmingCharacters(in: .whitespaces)
        let index = normalized.index(normalized.startIndex, offsetBy: min(1, normalized.count), limitedBy: normalized.endIndex) ?? normalized.endIndex
        let y = normalized[index..<normalized.endIndex]
        let x = normalized[..<index]
        if y == "?" || x == "?" { return "added" }
        if y == "D" || x == "D" { return "deleted" }
        if x == "R" || y == "R" { return "renamed" }
        if x == "A" || y == "A" { return "added" }
        return "modified"
    }
}
