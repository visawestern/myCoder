import Foundation

import MyCoderCore
import MyCoderStorage
/// Pre-execution gate that checks a tool call against the project's own
/// instruction file (AGENTS.md / PERCH.md / CLAUDE.md / miagents.md).
///
/// The rules are natural language, so the gate enforces only constraints it
/// can read deterministically: explicit allow-lists ("only git commit and git
/// push", "нельзя ничего в git кроме commit и push") and explicit deny-lists
/// ("never run git checkout", "do not use `rm -rf`"). A sentence without a
/// constraint cue is documentation, not a rule, and never blocks a call.
///
/// The gate is pure and synchronous: it reads the first existing instruction
/// file, parses it, and answers for one call. No model, no cache, no mutation.
/// The executor calls it BEFORE projectless/access/approval gates, so a
/// forbidden command is rejected instead of being offered to the user.
package enum ProjectToolRuleGate {

    /// One parsed project constraint.
    package struct Rule: Equatable, Hashable {
        package enum Kind: Equatable {
            /// The call is forbidden when it matches the listed actions.
            case deny
            /// Only the listed actions are allowed inside the rule's scope.
            case allowOnly
        }

        package enum Scope: Equatable {
            case git
            case shell
            case tool
        }

        package let kind: Kind
        package let scope: Scope
        package let source: String
        package let text: String
        package let gitActions: Set<String>
        package let shellCommands: [[String]]
        package let tools: Set<String>

        package init(kind: Kind, scope: Scope, source: String, text: String, gitActions: Set<String>, shellCommands: [[String]], tools: Set<String>) {
            self.kind = kind
            self.scope = scope
            self.source = source
            self.text = text
            self.gitActions = gitActions
            self.shellCommands = shellCommands
            self.tools = tools
        }

    }

    /// Result of analysing one call. `reason` is the text returned to the
    /// model when the call is blocked.
    package struct Analysis: Equatable {
        package let isAllowed: Bool
        package let rule: String?
        package let source: String?
        package let reason: String?

        package init(isAllowed: Bool, rule: String? = nil, source: String? = nil, reason: String? = nil) {
            self.isAllowed = isAllowed
            self.rule = rule
            self.source = source
            self.reason = reason
        }

    }

    /// Instruction file read cap: rules live near the top; 256 KB is enough.
    package static let maxInstructionBytes = 256 * 1024

    // MARK: - Public API

    /// Analyse one tool call against the project rules.
    ///
    /// - Input: `call` — raw model call; `projectRoot` — project folder;
    ///   `fileManager` — injected for tests.
    /// - Output: allowed analysis, or a blocked analysis with the matched rule
    ///   and the exact reason returned to the model.
    /// - What: deny rules win over allow-lists; an allow-list applies only to
    ///   its own scope (git / shell / tool) and only when the call actually
    ///   contains that scope.
    /// - Dependencies: `loadRules`, `actions(for:)`.
    package static func analyze(call: WebToolCall, projectRoot: String,
                        fileManager: FileManager = .default) -> Analysis {
        let rules = loadRules(projectRoot: projectRoot, fileManager: fileManager)
        guard !rules.isEmpty else { return allowed() }
        let callActions = actions(for: call)
        for rule in rules where rule.kind == .deny {
            if blocks(rule, callActions) { return blocked(rule, call: call) }
        }
        for rule in rules where rule.kind == .allowOnly {
            if applies(rule, callActions) && !allows(rule, callActions) {
                return blocked(rule, call: call)
            }
        }
        return allowed()
    }

    /// Refusal text for a blocked call, or nil when the call is allowed.
    ///
    /// - Input: raw model call and project root.
    /// - Output: `error: project rule blocks ...` or nil.
    /// - What: the single helper the executor uses; keeps the message format
    ///   in one place.
    /// - Dependencies: `analyze`.
    package static func refusal(call: WebToolCall, projectRoot: String,
                        fileManager: FileManager = .default) -> String? {
        let result = analyze(call: call, projectRoot: projectRoot, fileManager: fileManager)
        return result.isAllowed ? nil : result.reason
    }

    // MARK: - Loading

    /// Parse the first existing project instruction file.
    ///
    /// - Input: project root and file manager.
    /// - Output: rules in file order; empty when no instruction file exists or
    ///   it contains no enforceable constraint.
    /// - What: reuses `TurnEvidence.instructionFileNames` so the gate reads the
    ///   same priority file the model sees; parsing itself is deterministic
    ///   and lives in `ProjectToolRuleParser`.
    /// - Dependencies: `ProjectToolRuleParser.parse`.
    package static func loadRules(projectRoot: String,
                          fileManager: FileManager = .default) -> [Rule] {
        guard !projectRoot.isEmpty else { return [] }
        let root = URL(fileURLWithPath: projectRoot, isDirectory: true)
        for name in TurnEvidence.instructionFileNames {
            let url = root.appendingPathComponent(name)
            guard fileManager.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data.prefix(maxInstructionBytes), encoding: .utf8)
            else { continue }
            return ProjectToolRuleParser.parse(text, source: name)
        }
        return []
    }

    // MARK: - Call actions

    private struct CallActions {
        package var git: Set<String> = []
        package var shell: [[String]] = []
        package var tool: String?
    }

    /// Canonical, normalized actions contained in one call.
    ///
    /// - Input: raw model call.
    /// - Output: git verbs, shell segments, and canonical tool name.
    /// - What: aliases are resolved before analysis; a git tool expands to the
    ///   real side effects it performs (`git_branch` create → branch+checkout,
    ///   `git_commit` addAll → add+commit); `run_command` contributes both its
    ///   full shell segments and any git verbs inside them.
    /// - Dependencies: `WebToolProtocolEmulator`, `ProjectToolRuleParser`.
    private static func actions(for raw: WebToolCall) -> CallActions {
        let call = WebToolProtocolEmulator.canonicalized(raw)
        var result = CallActions()
        guard let tool = WebEmulatedTool(rawValue: call.name) else {
            result.tool = call.name.lowercased()
            return result
        }
        let arguments = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        result.tool = tool.rawValue
        switch tool {
        case .gitStatus: result.git.insert("status")
        case .gitDiff: result.git.insert("diff")
        case .gitLog: result.git.insert("log")
        case .gitCheckout: result.git.insert("checkout")
        case .gitCommit:
            result.git.insert("commit")
            if WebToolProtocolEmulator.isTruthyFlag(arguments["addAll"]) {
                result.git.insert("add")
            }
        case .gitPush: result.git.insert("push")
        case .gitPull: result.git.insert("pull")
        case .gitInit: result.git.insert("init")
        case .gitBranch:
            result.git.insert("branch")
            if WebToolProtocolEmulator.isTruthyFlag(arguments["create"]) {
                result.git.insert("checkout")
            }
        case .runCommand:
            let command = arguments["command"] ?? ""
            for segment in ProjectToolRuleParser.splitShellSegments(command) {
                result.shell.append(segment)
                result.git.formUnion(ProjectToolRuleParser.gitActions(in: segment))
            }
        default:
            break
        }
        return result
    }

    // MARK: - Matching

    /// Whether a deny rule matches the call.
    ///
    /// - Input: deny rule and call actions.
    /// - Output: true when any listed action is present.
    /// - What: git uses set intersection, shell uses segment prefix matching,
    ///   tool uses exact canonical membership.
    /// - Dependencies: `commandMatches`.
    private static func blocks(_ rule: Rule, _ actions: CallActions) -> Bool {
        switch rule.scope {
        case .git:
            return !actions.git.isDisjoint(with: rule.gitActions)
        case .shell:
            return actions.shell.contains { segment in
                rule.shellCommands.contains { commandMatches(segment, prefix: $0) }
            }
        case .tool:
            guard let tool = actions.tool else { return false }
            return rule.tools.contains(tool)
        }
    }

    /// Whether an allow-list rule governs this call at all.
    ///
    /// - Input: allow rule and call actions.
    /// - Output: true when the call contains that rule's scope.
    /// - What: a git-only rule never applies to a file tool and vice versa, so
    ///   an allow-list cannot silently forbid unrelated tools.
    /// - Dependencies: none.
    private static func applies(_ rule: Rule, _ actions: CallActions) -> Bool {
        switch rule.scope {
        case .git: return !actions.git.isEmpty
        case .shell: return !actions.shell.isEmpty
        case .tool: return actions.tool != nil
        }
    }

    /// Whether every action in the rule's scope is listed as allowed.
    ///
    /// - Input: allow rule and call actions.
    /// - Output: true when the call is fully covered.
    /// - What: git uses set containment; shell requires every segment to
    ///   prefix-match one allowed command; tool requires exact membership.
    /// - Dependencies: `commandMatches`.
    private static func allows(_ rule: Rule, _ actions: CallActions) -> Bool {
        switch rule.scope {
        case .git:
            return actions.git.isSubset(of: rule.gitActions)
        case .shell:
            return actions.shell.allSatisfy { segment in
                rule.shellCommands.contains { commandMatches(segment, prefix: $0) }
            }
        case .tool:
            guard let tool = actions.tool else { return true }
            return rule.tools.contains(tool)
        }
    }

    /// Prefix match between a call segment and a rule command.
    ///
    /// - Input: call tokens and allowed/denied command tokens.
    /// - Output: true when the call starts with the rule command.
    /// - What: extra arguments are allowed (`npm test --watch` matches
    ///   `npm test`); a shorter call never matches a longer rule.
    /// - Dependencies: none.
    private static func commandMatches(_ segment: [String], prefix: [String]) -> Bool {
        guard !prefix.isEmpty, segment.count >= prefix.count else { return false }
        return Array(segment.prefix(prefix.count)).map { $0.lowercased() }
            == prefix.map { $0.lowercased() }
    }

    // MARK: - Results

    /// The neutral allowed result.
    ///
    /// - Input: none.
    /// - Output: allowed analysis without a rule.
    /// - What: keeps call sites free of optional bookkeeping.
    /// - Dependencies: none.
    private static func allowed() -> Analysis {
        Analysis(isAllowed: true, rule: nil, source: nil, reason: nil)
    }

    /// Build the blocked analysis and the model-facing refusal.
    ///
    /// - Input: matched rule and original call.
    /// - Output: blocked analysis with a bounded, actionable reason.
    /// - What: names the tool, the exact rule text and its source file; states
    ///   that nothing was executed so the model does not retry blindly.
    /// - Dependencies: none.
    private static func blocked(_ rule: Rule, call: WebToolCall) -> Analysis {
        var subject = call.name
        if call.name == WebEmulatedTool.runCommand.rawValue {
            let command = (call.arguments["command"] ?? "").prefix(160)
            subject = "\(call.name) `\(command)`"
        }
        let reason = "error: project rule blocks \(subject): \(rule.text) "
            + "(\(rule.source)). The tool was not executed. Use an allowed action "
            + "or ask the user to change the rule."
        return Analysis(isAllowed: false, rule: rule.text,
                        source: rule.source, reason: reason)
    }
}
