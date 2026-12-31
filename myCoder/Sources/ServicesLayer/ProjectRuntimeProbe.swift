import Foundation
import MyCoderCore

/// A read of installed runtime metadata, never a shell evaluation. Do not extend
/// this to package managers or commands that execute project configuration.
struct ProjectRuntimeProbe: Sendable {
    /// Immutable host metadata access. Tests replace only this dependency;
    /// no model or tool argument may provide a resolver or launch function.
    struct Metadata: Sendable {
        let executable: @Sendable (String, String) -> String?
        let version: @Sendable (String) -> String?

        static let installed = Metadata(
            executable: { name, root in ProjectRuntimeProbe.executable(name, outside: root) },
            version: { path in ProjectRuntimeProbe.installedVersion(at: path) })
    }

    private enum Operation: Sendable {
        case locate([String])
        case version(String)
    }

    private struct Step: Sendable {
        let operation: Operation
        let requiresSuccess: Bool
        let quiet: Bool
    }

    private let steps: [Step]

    /// - Input: one exact foreground command from the project executor.
    /// - Output: a complete typed sequence or nil.
    /// - What: parse only lookups and version requests. Consume every token,
    ///   including connectors and the optional literal stderr sink.
    /// - Dependencies: no shell, expansion or text from previous tool calls.
    init?(_ command: String) {
        guard command.utf8.count <= 512, command.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let tokens = command.replacingOccurrences(of: "&&", with: " && ")
            .replacingOccurrences(of: ";", with: " ; ").split(separator: " ")
        var words = tokens[...]
        var parsed: [Step] = []
        var conditional = false
        let runtimes: Set<Substring> = ["node", "python3"]
        while let name = words.popFirst() {
            guard parsed.count < 6 else { return nil }
            let operation: Operation
            if name == "which" || name == "command" {
                if name == "command", words.popFirst() != "-v" { return nil }
                let names = words.prefix { runtimes.contains($0) }
                guard (1...2).contains(names.count) else { return nil }
                words = words.dropFirst(names.count)
                operation = .locate(names.map(String.init))
            } else {
                guard runtimes.contains(name), let flag = words.popFirst(),
                      flag == "--version" || (name == "node" ? flag == "-v" : flag == "-V") else { return nil }
                operation = .version(String(name))
            }
            let quiet = words.first == "2>/dev/null"
            if quiet { words.removeFirst() }
            parsed.append(Step(operation: operation, requiresSuccess: conditional, quiet: quiet))
            guard let separator = words.popFirst() else { break }
            guard !words.isEmpty, separator == ";" || separator == "&&" else { return nil }
            conditional = separator == "&&"
        }
        guard !parsed.isEmpty else { return nil }
        steps = parsed
    }

    /// - Input: a parsed probe and the selected project root.
    /// - Output: paths, validated versions and final exit status.
    /// - What: keep shell startup files, project shims, environment overrides
    ///   and free-form subprocess output out of the trusted result.
    /// - Dependencies: BoundedProcessRunner, BackgroundCommandLogic.
    func run(projectRoot: String, metadata: Metadata = .installed) async -> String {
        var lines: [String] = []
        var status = 0
        for step in steps {
            guard !Task.isCancelled else { return ToolCallSkipReason.cancelled.text }
            if step.requiresSuccess && status != 0 { continue }
            status = 0
            switch step.operation {
            case .locate(let names):
                for name in names {
                    if let path = metadata.executable(name, projectRoot) {
                        lines.append(path)
                    } else {
                        status = 1
                        if !step.quiet { lines.append(name + " not found on trusted PATH") }
                    }
                }
            case .version(let name):
                guard let path = metadata.executable(name, projectRoot) else {
                    status = 127
                    if !step.quiet { lines.append(name + " not found on trusted PATH") }
                    continue
                }
                #if os(macOS)
                // The system python3 path is an Apple developer-tool launcher,
                // not a selected interpreter. Do not trigger Xcode discovery,
                // installation or a different Python as a silent substitute.
                if name == "python3", path == "/usr/bin/python3" {
                    status = 126
                    lines.append("python3 version unavailable: Apple developer-tools launcher not run")
                    continue
                }
                #endif
                let observed = metadata.version(path)
                guard !Task.isCancelled else { return ToolCallSkipReason.cancelled.text }
                let prefix = name == "node" ? "v" : "Python "
                guard let version = observed?.trimmingCharacters(in: .whitespacesAndNewlines),
                      version.hasPrefix(prefix),
                      version.dropFirst(prefix.count).wholeMatch(of: #/[0-9]+(\.[0-9]+){1,3}/#) != nil else {
                    status = 1
                    if !step.quiet { lines.append(name + " version unavailable") }
                    continue
                }
                lines.append(version)
            }
        }
        return BackgroundCommandLogic.renderResult(output: lines.joined(separator: "\n"), exitCode: status)
    }

    /// - Input: a host-resolved executable path.
    /// - Output: raw successful version output or no evidence of a version.
    /// - What: uses fixed argv and an empty child environment, never a shell.
    /// - Dependencies: BoundedProcessRunner.
    private static func installedVersion(at path: String) -> String? {
        let result = BoundedProcessRunner.run(executable: "/usr/bin/env",
            arguments: ["-i", "PATH=/usr/bin:/bin", path, "--version"], workingDirectory: "/", timeout: 5)
        guard result.exitCode == 0, !result.timedOut, !result.truncated, result.launchError == nil else { return nil }
        return result.stdout
    }

    /// - Input: allowlisted runtime and canonical project.
    /// - Output: a system executable or validated package installation.
    /// - What: ignore relative PATH entries, user shims and symlinks into a workspace.
    /// - Dependencies: FileManager, ProcessInfo.
    private static func executable(_ name: String, outside root: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        for directory in path.split(separator: ":") where ["/usr/bin", "/opt/homebrew/bin", "/usr/local/bin"].contains(directory) {
            let candidate = String(directory) + "/" + name
            guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
            let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
            guard !resolved.hasPrefix(root + "/") else { return nil }
            if resolved == "/usr/bin/" + name { return resolved }
            if name == "node",
               resolved.wholeMatch(of: #//(opt/homebrew|usr/local)/Cellar/node(@[0-9.]+)?/[0-9._]+/bin/node/#) != nil {
                return resolved
            }
            if name == "python3",
               resolved.wholeMatch(of: #//(opt/homebrew|usr/local)/Cellar/python(@[0-9.]+)?/[0-9._]+/(Frameworks/Python\.framework/Versions/[0-9.]+/)?bin/python3(\.[0-9]+)?/#) != nil {
                return resolved
            }
        }
        return nil
    }
}
