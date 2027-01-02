import Foundation
import MyCoderCore

/// Policy for the orchestrator only. Manual approvals and automatic decisions
/// have separate lifetimes and never share a user grant.
package enum OrchestratorToolRisk: Sendable {
    case manual, projectEdit, assess

    /// - Input: the exact proposed tool and the executor's current project scope.
    /// - Output: direct local edit, internal model assessment, or mandatory user verdict.
    /// - What: classify the operation, not words in the file contents or card text.
    /// - Dependencies: tool normalization, host destructive guard and external-source ledger.
    static func route(_ call: WebToolCall, executor: ProjectWebToolExecutor) -> Self {
        // The new root has no stored search scope until the first write commits.
        if executor.creatingFirstProjectFile, !executor.isProjectless,
           executor.projectlessWriteSelectionCurrent != nil,
           !executor.untrustedSources.hasExternalRead,
           WebToolProtocolEmulator.canonicalized(call).name == "write_file" {
            return route(call, root: executor.projectRoot, reviewedOutput: false)
        }
        guard executor.effectiveProjectSearchScope != nil else { return .manual }
        if executor.untrustedSources.hasExternalRead && !executor.untrustedSources.hasOnlyReviewedCommands {
            // External text cannot authorize any operation. Only ordinary project edits
            // may be resubmitted to the independent reviewer with the original user goal.
            guard route(call, root: executor.projectRoot, reviewedOutput: false) == .projectEdit else { return .manual }
        }
        return route(call, root: executor.projectRoot, reviewedOutput: executor.untrustedSources.hasExternalRead)
    }

    /// - Input: operation and the verified root of the parent or worker.
    /// - Output: host safety classification.
    /// - What: share the same path and shell checks for both approval paths.
    /// - Dependencies: WebToolAccessGate.
    package static func route(_ call: WebToolCall, root: String, reviewedOutput: Bool) -> Self {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              WebToolAccessGate.destructiveReason(for: canonical) == nil,
              WebToolAccessGate.outOfProjectPath(for: canonical, projectRoot: root) == nil,
              let tool = WebEmulatedTool(rawValue: canonical.name) else { return .manual }
        let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: canonical.arguments)
        switch tool {
        case .writeFile, .editFile, .appendFile:
            guard let path = args["path"], ordinaryFile(path, root: root) else { return .manual }
            if !reviewedOutput { return .projectEdit }
            return assessmentPayload(call, root: root) == nil ? .manual : .assess
        case .runCommand:
            // The shell is not a project sandbox. Only the ordinary, fixed
            // build/test invocation surface may use this delegated path.
            // Remote commands require an independently captured target grant.
            guard Set(args.keys) == ["command"], let command = args["command"],
                  isRoutineLocalCommand(command), assessmentPayload(call, root: root) != nil else { return .manual }
            return .assess
        case .gitCommit, .gitInit:
            return assessmentPayload(call, root: root) == nil ? .manual : .assess
        default:
            // Publishing, interacting with logged-in sites and third-party
            // tools may have consequences outside this project.
            return .manual
        }
    }

    /// - Input: the exact proposed operation and its verified project.
    /// - Output: complete bounded normalized arguments, or nil for a manual verdict.
    /// - What: never approve unseen truncated file contents or send recognized secrets.
    /// - Dependencies: JSONSerialization, SecretRedactor.
    static func assessmentPayload(_ call: WebToolCall, root: String) -> String? {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: canonical.name) else { return nil }
        let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: canonical.arguments)
        let object: [String: Any] = ["tool": tool.rawValue, "projectRoot": root, "arguments": args]
        let bytes: Data
        do {
            bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        } catch {
            return nil
        }
        guard bytes.count <= 32_768, let payload = String(data: bytes, encoding: .utf8),
              SecretRedactor.redact(payload).utf8.elementsEqual(payload.utf8) else { return nil }
        return payload
    }

    /// - Input: literal shell command rooted in the registered coding project.
    /// - Output: whether it is a bounded conventional local build/test invocation.
    /// - What: no remote hosts, substitutions, shell composition, redirects, arbitrary executable,
    ///   environment override or unknown flag can acquire delegated shell permission.
    /// - Dependencies: fixed command and flag grammar.
    static func isRoutineLocalCommand(_ command: String) -> Bool {
        guard command.utf8.count <= 2_000,
              command.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || [32, 45, 46, 47, 95].contains($0) }) else { return false }
        let words = command.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return false }
        if words.count == 2, words[0] == "python3", words[1].hasPrefix("tests/test_"),
           words[1].hasSuffix(".py"), !words[1].contains(".."),
           words[1].filter({ $0 == "/" }).count == 1 { return true }
        let fixed: [[String]] = [
            ["npm", "test"], ["npm", "run", "test"], ["npm", "run", "build"],
            ["pnpm", "test"], ["pnpm", "run", "build"],
            ["yarn", "test"], ["yarn", "build"],
            ["make", "test"], ["make", "check"], ["make", "build"],
            ["go", "test"], ["go", "test", "./..."], ["go", "build"], ["go", "build", "./..."],
            ["python3", "-m", "pytest"], ["python3", "-m", "pytest", "-q"],
            ["python3", "-m", "unittest"], ["python3", "-m", "unittest", "discover"],
            ["python3", "-m", "unittest", "-q"], ["pytest", "-q"]
        ]
        if fixed.contains(words) { return true }
        let swift = words[0] == "swift" && ["build", "test"].contains(words[1])
        let cargo = words[0] == "cargo" && ["build", "test", "check"].contains(words[1])
        guard swift || cargo else { return false }
        var rest = words.dropFirst(2)
        while let flag = rest.popFirst() {
            switch flag {
            case "--jobs", "-j":
                guard let value = rest.popFirst(), let count = Int(value), (1...64).contains(count) else { return false }
            case "--configuration", "-c":
                guard swift, let value = rest.popFirst(), ["debug", "release"].contains(value) else { return false }
            case "--filter" where swift && words[1] == "test":
                guard let value = rest.popFirst(), !value.hasPrefix("-"), !value.hasPrefix("/"),
                      value.utf8.count <= 200 else { return false }
            case "--no-parallel", "--parallel":
                guard swift && words[1] == "test" else { return false }
            case "--release", "--offline", "--locked":
                guard cargo else { return false }
            default:
                return false
            }
        }
        return true
    }

    /// - Input: normalized path and an already verified project directory.
    /// - Output: true only for ordinary project files or a new leaf/subtree.
    /// - What: check every component including dangling links, special files,
    ///   hard links, credentials and directories with machine-level effects.
    /// - Dependencies: lstat, ProjectFileIndexLogic, WebToolProtocolEmulator.
    private static func ordinaryFile(_ path: String, root: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("~"), !path.utf8.contains(0),
              WebToolProtocolEmulator.isPathInsideRoot(path, root: root) else { return false }
        var relative = path
        if path.hasPrefix("/") {
            guard path.utf8.starts(with: (root + "/").utf8) else { return false }
            relative = String(path.dropFirst(root.count + 1))
        }
        let parts = relative.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, !relative.hasSuffix("/") else { return false }
        let protected: Set<String> = [".git", ".ssh", ".gnupg", ".aws", ".github", ".mycoder",
                                      ".vscode", ".idea", ".gitmodules", ".gitconfig", ".npmrc", ".netrc"]
        var current = root
        for (index, part) in parts.enumerated() {
            guard part != "..", !protected.contains(part.lowercased()),
                  !ProjectFileIndexLogic.isSecretFile(relativePath: String(part)) else { return false }
            current += "/" + part
            var info = stat()
            if lstat(current, &info) != 0 {
                guard errno == ENOENT else { return false }
                continue
            }
            let type = info.st_mode & S_IFMT
            if index + 1 == parts.count {
                guard type == S_IFREG, info.st_nlink == 1 else { return false }
            } else if type != S_IFDIR { return false }
        }
        return true
    }
}
