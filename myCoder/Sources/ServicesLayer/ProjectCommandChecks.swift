import Foundation
import MyCoderCore

/// A local run proposed by the user, never an instruction supplied by a model.
package struct ProjectCommandChecks: Sendable {
    package let directory: String
    package let commands: [String]

    package enum Preparation: Sendable {
        case ready(ProjectCommandChecks)
        case noRunner
        case invalidSelector
    }

    /// - Input: chat root, optional test name and whether to check Git changes.
    /// - Output: an explicit list of commands for approval or a reason to stop.
    /// - What: allow a single safe test selector, never arbitrary shell arguments.
    /// - Dependencies: TestRunnerDetector and local project marker files.
    package static func prepare(directory: String, arguments: String, verify: Bool) -> Preparation {
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        guard let runner = TestRunnerDetector.detect(in: root.path) else { return .noRunner }
        let selector = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        var commands: [String] = []
        if verify && FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) {
            commands.append("git --no-pager diff --check --no-ext-diff --no-textconv HEAD --")
        }
        if selector.isEmpty {
            commands.append(runner)
        } else {
            guard selector.utf8.count <= 128,
                  selector.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_./:-]*\z"#, options: .regularExpression) != nil,
                  !selector.contains("..") else { return .invalidSelector }
            switch runner {
            case "swift test": commands.append("swift test --filter \(selector)")
            case "cargo test": commands.append("cargo test \(selector)")
            case "pytest": commands.append("pytest -k \(selector)")
            default: return .invalidSelector
            }
        }
        return .ready(ProjectCommandChecks(directory: root.path, commands: commands))
    }

    /// - Input: explicit user permission and the bounded process runner.
    /// - Output: console excerpts labelled by their actual exit codes, nil on refusal.
    /// - What: run exactly the approved list, retaining failures even when later tests pass.
    /// - Dependencies: ProjectShellRunner, SecretRedactor.
    package func execute(approved: Bool,
                         run: (String, String) -> ProjectShellResult = { command, root in
                             ProjectShellRunner.run(command: command, workingDirectory: root,
                                                    timeoutSeconds: 900, projectRoot: root)
                         }) -> String? {
        guard approved else { return nil }
        return commands.map { command in
            let result = run(command, directory)
            let output = SecretRedactor.redact(result.output)
            let excerpt = output.count > 6000
                ? "…\n" + String(output.suffix(6000)) : output
            return "$ \(command) · exit \(result.exitCode)\n\(excerpt)"
        }.joined(separator: "\n\n")
    }
}

/// Local, bounded TODO scan, kept separate from the model context and file index.
package enum ProjectTodoSearch {
    package struct Report: Sendable {
        package var lines = [String]()
        package var files = 0
        package var partial = false
    }

    /// - Input: chat root, optional literal filter and result cap.
    /// - Output: bounded project-relative lines and coverage information.
    /// - What: skip hidden paths, symlinks, binary data, credentials and ignored entries.
    /// - Dependencies: FileManager, ProjectFileIndexLogic, SecretRedactor.
    package static func scan(directory: String, filter: String, limit: Int = 50) -> Report {
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        var result = Report()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return Report(partial: true) }
        let ignores = ignorePatterns(root: root)
        var budget = 32 * 1024 * 1024
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = #/\b(?:TODO|FIXME)\b/#
        let deadline = ContinuousClock.now + .seconds(8)
        for (index, item) in entries.enumerated() {
            guard index < 30_000, !Task.isCancelled, ContinuousClock.now < deadline,
                  budget > 0, result.lines.count < limit else {
                      result.partial = true
                      break
                  }
            guard let url = item as? URL else { continue }
            let path = ProjectFileScanner.relativePath(of: url, from: root)
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true || ProjectFileIndexLogic.shouldExclude(
                    relativePath: path, gitignorePatterns: ignores
                ) {
                    if values.isDirectory == true { entries.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true, let size = values.fileSize,
                      !ProjectFileIndexLogic.isSecretFile(relativePath: path) else { continue }
                guard size <= min(budget, 512 * 1024) else {
                    result.partial = true
                    continue
                }
                budget -= size
                let data = try Data(contentsOf: url)
                guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { continue }
                result.files += 1
                guard text.contains("TODO") || text.contains("FIXME") else { continue }
                for (offset, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    guard line.contains(marker),
                          query.isEmpty || path.localizedCaseInsensitiveContains(query)
                            || line.localizedCaseInsensitiveContains(query) else { continue }
                    if result.lines.count >= limit {
                        result.partial = true
                        return result
                    }
                    let excerpt = line.trimmingCharacters(in: .whitespaces).prefix(200)
                    result.lines.append(SecretRedactor.redact("\(path):\(offset + 1): \(excerpt)"))
                }
            } catch { result.partial = true }
        }
        return result
    }

    /// - Input: resolved project directory.
    /// - Output: root ignore rules for the shared project exclusion matcher.
    /// - What: avoid following symlinked or oversized ignore files.
    /// - Dependencies: Foundation.
    private static func ignorePatterns(root: URL) -> [String] {
        let url = root.appendingPathComponent(".gitignore")
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= 64 * 1024 else { return [] }
            return try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
        } catch { return [] }
    }
}
