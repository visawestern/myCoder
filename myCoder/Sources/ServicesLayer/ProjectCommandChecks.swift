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
    /// - What: skip hidden paths, links, binary output, credentials and uncertain local ignore policy.
    /// - Dependencies: FileManager, ProjectTodoBoundedReader, ProjectFileIndexLogic, SecretRedactor.
    package static func scan(directory: String, filter: String, limit: Int = 50) -> Report {
        guard !directory.isEmpty else { return Report(partial: true) }
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        guard let reader = ProjectTodoBoundedReader(root: root) else { return Report(partial: true) }
        var result = Report()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return Report(partial: true) }
        var budget = 32 * 1024 * 1024
        guard let ignores = rootIgnorePatterns(reader: reader, budget: &budget) else { return Report(partial: true) }
        let standardized = root.standardizedFileURL.path
        let prefix = standardized.hasSuffix("/") ? standardized : standardized + "/"
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let deadline = ContinuousClock.now + .seconds(8)
        for (index, item) in entries.enumerated() {
            guard index < 30_000, !Task.isCancelled, ContinuousClock.now < deadline,
                  budget > 0, result.lines.count < limit else {
                      result.partial = true
                      break
                  }
            guard let url = item as? URL else { continue }
            guard reader.stillOwnsRoot(root), reader.stillOwnsRootPolicy() else { return Report(partial: true) }
            guard let path = relativePath(url, prefix: prefix) else {
                result.partial = true
                continue
            }
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true || ProjectFileIndexLogic.shouldExclude(
                    relativePath: path, gitignorePatterns: ignores
                ) {
                    if values.isDirectory == true { entries.skipDescendants() }
                    continue
                }
                if values.isDirectory == true {
                    if !reader.nestedIgnoreAbsent(relativeDirectory: path) {
                        entries.skipDescendants()
                        result.partial = true
                    }
                    continue
                }
                guard values.isRegularFile == true, let size = values.fileSize, size >= 0,
                      !ProjectFileIndexLogic.isSecretFile(relativePath: path) else { continue }
                guard let text = readCandidate(path, size: size, reader: reader,
                                               budget: &budget, partial: &result.partial) else { continue }
                guard reader.stillOwnsRoot(root), reader.stillOwnsRootPolicy() else { return Report(partial: true) }
                result.files += 1
                if !appendMatches(text, path: path, query: query, limit: limit, report: &result) { break }
            } catch {
                entries.skipDescendants()
                result.partial = true
            }
        }
        guard reader.stillOwnsRoot(root), reader.stillOwnsRootPolicy() else { return Report(partial: true) }
        return result
    }

    /// - Input: enumerated URL and the exact root path prefix including slash.
    /// - Output: literal child path or nil, never a fallback name from outside.
    /// - What: retain byte identity even for canonically equivalent Unicode spellings.
    /// - Dependencies: Foundation URL standardization and UTF-8.
    private static func relativePath(_ url: URL, prefix: String) -> String? {
        let full = url.standardizedFileURL.path
        guard full.utf8.starts(with: prefix.utf8) else { return nil }
        return String(decoding: full.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    /// - Input: root descriptor and shared remaining scan allowance.
    /// - Output: the existing root-only ignore policy, or nil when it cannot be read safely.
    /// - What: absence is empty; redirected/unreadable/invalid/unsupported policy fails closed.
    /// - Dependencies: ProjectTodoBoundedReader and existing supported local patterns; no global/info exclusions.
    private static func rootIgnorePatterns(reader: ProjectTodoBoundedReader, budget: inout Int) -> [String]? {
        switch reader.captureRootIgnorePolicy(limit: 64 * 1024) {
        case .missing: return []
        case .data(let data):
            budget -= data.count
            return parseRootIgnorePatterns(data)
        case .refused: return nil
        }
    }

    /// - Input: exact bounded root ignore bytes.
    /// - Output: supported LF/CRLF policy only, never ambiguous separators or controls.
    /// - What: refuse BOM and Unicode/newline/control ambiguities rather than misparse ignored paths.
    /// - Dependencies: UTF-8 and supportedRootIgnorePattern.
    private static func parseRootIgnorePatterns(_ data: Data) -> [String]? {
        // Foundation's UTF-8 decoder can consume a leading BOM. Reject its
        // raw bytes first, including when it starts a later policy line.
        guard data.range(of: Data([0xEF, 0xBB, 0xBF])) == nil else { return nil }
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        var patterns = [String]()
        for (index, line) in lines.enumerated() {
            let bytes = index < lines.count - 1 && line.last == 13 ? line.dropLast() : line
            guard let pattern = String(data: Data(bytes), encoding: .utf8),
                  !pattern.unicodeScalars.contains(where: {
                      $0.value == 0xFEFF || CharacterSet.controlCharacters.contains($0)
                        || CharacterSet.newlines.contains($0)
                  }), supportedRootIgnorePattern(pattern) else { return nil }
            patterns.append(pattern)
        }
        return patterns
    }

    /// - Input: one root-local ignore pattern.
    /// - Output: true only for the existing conservative positive segment, directory or suffix matcher.
    /// - What: reject negation, anchored/internal path, escaped, complex glob and significant whitespace.
    /// - Dependencies: ProjectFileIndexLogic simple matcher; a complex policy yields a partial refusal.
    private static func supportedRootIgnorePattern(_ raw: String) -> Bool {
        if raw.isEmpty || raw.hasPrefix("#") { return true }
        guard raw == raw.trimmingCharacters(in: .whitespaces), !raw.hasPrefix("!") else { return false }
        var literal = raw
        if literal.hasSuffix("/") { literal.removeLast() }
        guard !literal.isEmpty, !literal.contains("/") else { return false }
        if literal.hasPrefix("*.") { literal.removeFirst(2) }
        return !literal.isEmpty && !literal.contains(where: { "*?[]\\".contains($0) })
    }

    /// - Input: enumerator candidate and size, root descriptor and remaining byte budget.
    /// - Output: only complete UTF-8 text without NUL, or nil.
    /// - What: charge actual bounded content bytes; never parse binary or a partial growing file.
    /// - Dependencies: ProjectTodoBoundedReader and UTF-8 decoding.
    private static func readCandidate(_ path: String, size: Int, reader: ProjectTodoBoundedReader,
                                      budget: inout Int, partial: inout Bool) -> String? {
        let limit = min(budget, 512 * 1024)
        guard size <= limit else {
            partial = true
            return nil
        }
        switch reader.read(relativePath: path, limit: limit) {
        case .data(let data):
            budget -= data.count
            guard !data.contains(0) else { return nil }
            return String(data: data, encoding: .utf8)
        case .missing:
            partial = true
            return nil
        case .refused(let consumed):
            budget -= consumed
            partial = true
            return nil
        }
    }

    /// - Input: complete admitted text, relative path, literal filter and report cap.
    /// - Output: false only if the existing result limit interrupts this file.
    /// - What: preserve line markers, numbering, bounded excerpts and redaction.
    /// - Dependencies: marker regex and SecretRedactor.
    private static func appendMatches(_ text: String, path: String, query: String,
                                      limit: Int, report: inout Report) -> Bool {
        guard text.contains("TODO") || text.contains("FIXME") else { return true }
        let marker = #/\b(?:TODO|FIXME)\b/#
        for (offset, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard line.contains(marker),
                  query.isEmpty || path.localizedCaseInsensitiveContains(query)
                    || line.localizedCaseInsensitiveContains(query) else { continue }
            if report.lines.count >= limit {
                report.partial = true
                return false
            }
            let excerpt = line.trimmingCharacters(in: .whitespaces).prefix(200)
            report.lines.append(SecretRedactor.redact("\(path):\(offset + 1): \(excerpt)"))
        }
        return true
    }
}
