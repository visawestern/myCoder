import Foundation

import MyCoderCore
import MyCoderStorage
/// Deterministic parser for project tool constraints.
///
/// The input is the project's instruction file and the output is a small set of
/// enforceable rules. Parsing is deliberately conservative: every rule needs an
/// explicit allow/deny cue and an explicitly named action, so documentation
/// ("use `git checkout` to switch branches") never turns into a block.
package enum ProjectToolRuleParser {

    /// Git verbs the parser understands inside a rule and inside a command.
    package static let knownGitVerbs: Set<String> = [
        "add", "am", "apply", "archive", "bisect", "blame", "branch", "bundle",
        "checkout", "cherry-pick", "clean", "clone", "commit", "config",
        "describe", "diff", "fetch", "format-patch", "fsck", "gc", "grep",
        "init", "log", "merge", "mergetool", "mv", "notes", "pull", "push",
        "rebase", "reflog", "remote", "reset", "restore", "revert", "rm",
        "shortlog", "show", "stash", "status", "submodule", "switch", "tag",
        "worktree"
    ]

    /// Binaries the shell parser recognises in rule text. Only these start a
    /// command phrase; ordinary prose words are ignored.
    package static let knownShellBinaries: Set<String> = [
        "bash", "brew", "bundle", "bun", "chmod", "chown", "composer", "cp",
        "curl", "dd", "docker", "dotnet", "env", "find", "git", "go", "grep",
        "kill", "kubectl", "make", "mkdir", "mv", "node", "npm", "npx", "php",
        "pip", "pip3", "pnpm", "python", "python3", "rm", "rsync", "scp",
        "sed", "sh", "ssh", "sudo", "swift", "terraform", "touch", "wget",
        "xcodebuild", "yarn", "zsh"
    ]

    /// Words that end a command phrase in prose.
    package static let shellStopWords: Set<String> = [
        "and", "or", "but", "are", "is", "be", "may", "can", "must",
        "should", "allowed", "permitted", "only", "except", "и", "или",
        "но", "разрешено", "разрешены", "только", "кроме", "нельзя"
    ]

    /// Rule text is capped so one pathological line never bloats a result.
    package static let maxRuleCharacters = 240

    /// One allow/deny cue found in a line.
    package struct Cue {
        package let kind: ProjectToolRuleGate.Rule.Kind
        package let token: String

        package init(kind: ProjectToolRuleGate.Rule.Kind, token: String) {
            self.kind = kind
            self.token = token
        }

    }

    // MARK: - Entry point

    /// Parse constraint lines out of one instruction file.
    ///
    /// - Input: instruction text and the source file name.
    /// - Output: deduplicated rules.
    /// - What: tracks markdown headings for git context, skips fenced blocks,
    ///   strips list markers, and turns each line carrying an allow/deny cue
    ///   into one rule per detected scope.
    /// - Dependencies: `cue(in:)`, `gitActionsInRule`, `shellCommandsInRule`,
    ///   `toolNamesInRule`.
    package static func parse(_ text: String, source: String) -> [ProjectToolRuleGate.Rule] {
        var rules: [ProjectToolRuleGate.Rule] = []
        var heading = ""
        var inFence = false
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if trimmed.hasPrefix("#") {
                heading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                continue
            }
            let line = stripListMarker(trimmed)
            guard !line.isEmpty else { continue }
            guard let cue = cue(in: line) else { continue }
            let context = (heading + " " + line).lowercased()
            let mentionsGit = context.contains("git") || context.contains("гит")
            let allowedClause = cue.kind == .allowOnly ? allowedPart(of: line, cue: cue) : line

            let git = gitActionsInRule(line, allowedClause: allowedClause,
                                       mentionsGit: mentionsGit,
                                       allowOnly: cue.kind == .allowOnly)
            if !git.isEmpty {
                rules.append(ProjectToolRuleGate.Rule(
                    kind: cue.kind, scope: .git, source: source, text: ruleText(line),
                    gitActions: git, shellCommands: [], tools: []))
            }
            let shell = shellCommandsInRule(line)
            if !shell.isEmpty {
                rules.append(ProjectToolRuleGate.Rule(
                    kind: cue.kind, scope: .shell, source: source, text: ruleText(line),
                    gitActions: [], shellCommands: shell, tools: []))
            }
            let tools = toolNamesInRule(line)
            if !tools.isEmpty && git.isEmpty {
                rules.append(ProjectToolRuleGate.Rule(
                    kind: cue.kind, scope: .tool, source: source, text: ruleText(line),
                    gitActions: [], shellCommands: [], tools: tools))
            }
        }
        return deduplicated(rules)
    }

    // MARK: - Cues

    /// Detect an allow-list or deny-list cue in one line.
    ///
    /// - Input: one cleaned rule line.
    /// - Output: cue kind and the matched token, or nil for documentation.
    /// - What: "not allowed" is checked before "allowed"; an allow-list cue
    ///   (only/except/кроме/только) wins over a simultaneous "do not", because
    ///   "do not run git except commit" is an allow-list, not a deny of commit.
    /// - Dependencies: none.
    package static func cue(in line: String) -> Cue? {
        let lower = line.lowercased()
        let denyFirst = ["not allowed", "not permitted", "не разрешено", "не разрешены"]
        if let token = denyFirst.first(where: { lower.contains($0) }) {
            return Cue(kind: .deny, token: token)
        }
        let allowTokens = ["may only", "only", "except", "other than", "permitted",
                           "allowed", "разрешено", "разрешены", "разрешён",
                           "только", "кроме", "за исключением"]
        if let token = allowTokens.first(where: { lower.contains($0) }) {
            return Cue(kind: .allowOnly, token: token)
        }
        let denyTokens = ["never", "do not", "don't", "must not", "may not",
                          "cannot", "can't", "forbidden", "prohibited", "нельзя",
                          "запрещено", "запрещается", "не вызывай", "не используй",
                          "не запускай", "не делай", "не должно"]
        if let token = denyTokens.first(where: { lower.contains($0) }) {
            return Cue(kind: .deny, token: token)
        }
        return nil
    }

    /// The part after the allow cue; the whole line when the cue is trailing.
    ///
    /// - Input: rule line and its cue.
    /// - Output: lowercase clause to scan for allowed actions.
    /// - What: a trailing cue yields an empty clause, so the whole line is the
    ///   action list; this keeps "git commit and git push are allowed" working.
    /// - Dependencies: none.
    package static func allowedPart(of line: String, cue: Cue) -> String {
        let lower = line.lowercased()
        guard let range = lower.range(of: cue.token) else { return lower }
        let tail = String(lower[range.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: " :—-"))
        return tail.isEmpty ? lower : tail
    }

    // MARK: - Git rules

    /// Git actions named by a rule line.
    ///
    /// - Input: raw line, allow clause, whether the line mentions git, and cue
    ///   kind.
    /// - Output: canonical git verbs.
    /// - What: deny rules require an explicit `git <verb>` or a backticked
    ///   command, so "never commit secrets" never blocks commits. Allow-lists
    ///   accept bare verbs when the line is about git ("only commit and push").
    /// - Dependencies: `gitVerbs(in:)`, `knownGitVerbs`.
    package static func gitActionsInRule(_ line: String, allowedClause: String,
                                 mentionsGit: Bool, allowOnly: Bool) -> Set<String> {
        var actions = gitVerbs(in: allowedClause)
        if actions.isEmpty && allowOnly && mentionsGit {
            let lower = allowedClause.lowercased()
            for word in lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }) {
                let verb = normalizedGitVerb(String(word))
                if knownGitVerbs.contains(verb) { actions.insert(verb) }
            }
        }
        if actions.isEmpty && !allowOnly && mentionsGit {
            for command in backtickedSpans(line) {
                actions.formUnion(gitVerbs(in: command.lowercased()))
            }
        }
        return actions
    }

    /// Git verbs from `git <verb>` phrases in a string.
    ///
    /// - Input: lowercase text.
    /// - Output: canonical verbs; empty when none found.
    /// - What: also accepts `git_checkout` spellings and normalizes plurals
    ///   ("commits" → "commit").
    /// - Dependencies: `normalizedGitVerb`.
    package static func gitVerbs(in text: String) -> Set<String> {
        var result = Set<String>()
        let pattern = #"\bgit[\s_-]+([a-z][a-z0-9-]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return result
        }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges > 1 else { continue }
            result.insert(normalizedGitVerb(ns.substring(with: match.range(at: 1))))
        }
        return result
    }

    /// Normalize a captured git verb.
    ///
    /// - Input: raw verb token.
    /// - Output: lowercase known verb, singularized known plural, or the raw
    ///   lowercase token so an unknown deny rule still matches itself.
    /// - What: strips command punctuation and accepts English plurals.
    /// - Dependencies: `knownGitVerbs`.
    package static func normalizedGitVerb(_ raw: String) -> String {
        let verb = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "`'\",.;:"))
        if knownGitVerbs.contains(verb) { return verb }
        if verb.hasSuffix("s"), knownGitVerbs.contains(String(verb.dropLast())) {
            return String(verb.dropLast())
        }
        return verb
    }

    // MARK: - Shell rules

    /// Shell command phrases named by a rule line.
    ///
    /// - Input: one rule line.
    /// - Output: token arrays for backticked commands plus known binaries in
    ///   prose, in line order, deduplicated.
    /// - What: `git` is handled by the git parser and is not duplicated here.
    /// - Dependencies: `tokens`, `knownShellBinaries`, `shellStopWords`.
    package static func shellCommandsInRule(_ line: String) -> [[String]] {
        var commands: [[String]] = []
        for span in backtickedSpans(line) {
            let parts = tokens(span)
            guard let first = parts.first?.lowercased(), first != "git",
                  knownShellBinaries.contains(first) else { continue }
            commands.append(parts)
        }
        let prose = tokens(line)
        for (index, token) in prose.enumerated() {
            let binary = token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "`'\",.;:"))
            guard binary != "git", knownShellBinaries.contains(binary) else { continue }
            var command: [String] = [binary]
            var cursor = index + 1
            while cursor < prose.count && command.count < 8 {
                let next = prose[cursor]
                let cleaned = next.trimmingCharacters(in: CharacterSet(charactersIn: "`'\",.;:"))
                if shellStopWords.contains(cleaned.lowercased()) { break }
                if cleaned.hasPrefix("`") || cleaned.hasSuffix("`") { break }
                command.append(cleaned)
                cursor += 1
            }
            commands.append(command)
        }
        var seen = Set<String>()
        return commands.filter { seen.insert($0.joined(separator: " ")).inserted }
    }

    /// Split a shell command into tokenized segments at `;`, `|`, `&`, and
    /// newlines, respecting quotes.
    ///
    /// - Input: raw command string.
    /// - Output: non-empty token segments.
    /// - What: each segment is analysed independently, so an allow-list cannot
    ///   be bypassed with `allowed ; forbidden`.
    /// - Dependencies: `tokens`.
    package static func splitShellSegments(_ command: String) -> [[String]] {
        var segments: [[String]] = []
        var current = ""
        var quote: Character?
        for character in command {
            if character == "\"" || character == "'" {
                if quote == character { quote = nil } else if quote == nil { quote = character }
                current.append(character)
                continue
            }
            if quote == nil && (character == ";" || character == "|"
                || character == "&" || character == "\n") {
                appendSegment(current, to: &segments)
                current = ""
                continue
            }
            current.append(character)
        }
        appendSegment(current, to: &segments)
        return segments
    }

    /// Append one non-empty segment, dropping leading environment assignments.
    ///
    /// - Input: raw segment text and the output array.
    /// - Output: none; mutates `segments`.
    /// - What: `FOO=bar npm test` becomes `npm test` so rules match the real
    ///   command, not the environment prefix.
    /// - Dependencies: `tokens`.
    package static func appendSegment(_ raw: String, to segments: inout [[String]]) {
        var parts = tokens(raw)
        while let first = parts.first, first.contains("="), !first.hasPrefix("-") {
            parts.removeFirst()
        }
        guard !parts.isEmpty else { return }
        segments.append(parts)
    }

    /// Whitespace tokens with surrounding quotes removed.
    ///
    /// - Input: text fragment.
    /// - Output: non-empty tokens.
    /// - What: removes backticks and quotes that belong to markdown, keeping
    ///   the command text itself.
    /// - Dependencies: none.
    package static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).compactMap { part in
            let token = part.trimmingCharacters(in: CharacterSet(charactersIn: "`'\""))
            return token.isEmpty ? nil : token
        }
    }

    /// Backticked spans of a line, in order.
    ///
    /// - Input: markdown text.
    /// - Output: span contents without backticks.
    /// - What: unclosed backticks are ignored, so a malformed line cannot
    ///   produce a phantom command.
    /// - Dependencies: none.
    package static func backtickedSpans(_ line: String) -> [String] {
        var spans: [String] = []
        var current: String?
        for character in line {
            if character == "`" {
                if let span = current {
                    spans.append(span)
                    current = nil
                } else {
                    current = ""
                }
            } else if current != nil {
                current?.append(character)
            }
        }
        return spans
    }

    // MARK: - Tool rules

    /// Known tool names named by a rule line.
    ///
    /// - Input: one rule line.
    /// - Output: canonical emulated tool raw values.
    /// - What: only exact raw values (`write_file`, `run_command`, ...) or
    ///   backticked aliases are accepted; ordinary verbs such as "commit" are
    ///   never treated as tool names.
    /// - Dependencies: `WebEmulatedTool`.
    package static func toolNamesInRule(_ line: String) -> Set<String> {
        let known = Set(WebEmulatedTool.allCases.map(\.rawValue))
        var result = Set<String>()
        for token in tokens(line) {
            let cleaned = token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "`'\",.;:"))
            if known.contains(cleaned) { result.insert(cleaned) }
        }
        for span in backtickedSpans(line) {
            let cleaned = span.trimmingCharacters(in: .whitespaces).lowercased()
            if let canonical = WebToolProtocolEmulator.canonicalToolName(cleaned),
               known.contains(canonical) {
                result.insert(canonical)
            }
        }
        return result
    }

    // MARK: - Line helpers

    /// Remove a markdown list marker from a line.
    ///
    /// - Input: trimmed raw line.
    /// - Output: line without `-`, `*`, `+`, `1.` or `1)` prefixes.
    /// - What: keeps the rule text readable in refusals.
    /// - Dependencies: none.
    package static func stripListMarker(_ line: String) -> String {
        var value = line
        for marker in ["- ", "* ", "+ "] where value.hasPrefix(marker) {
            value = String(value.dropFirst(marker.count))
            break
        }
        let digits = value.prefix { $0.isNumber }
        if !digits.isEmpty {
            let rest = value.dropFirst(digits.count)
            if rest.hasPrefix(".") || rest.hasPrefix(")") {
                value = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// Bound one rule line for the refusal message.
    ///
    /// - Input: cleaned rule line.
    /// - Output: line capped at `maxRuleCharacters`.
    /// - What: prevents a pathological instruction file from bloating every
    ///   tool result.
    /// - Dependencies: `maxRuleCharacters`.
    package static func ruleText(_ line: String) -> String {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count <= maxRuleCharacters
            ? clean
            : String(clean.prefix(maxRuleCharacters)) + "…"
    }

    /// Drop exact duplicates while keeping first-seen order.
    ///
    /// - Input: parsed rules.
    /// - Output: unique rules.
    /// - What: a rule repeated in two bullets is enforced once.
    /// - Dependencies: `Rule: Hashable`.
    package static func deduplicated(_ rules: [ProjectToolRuleGate.Rule]) -> [ProjectToolRuleGate.Rule] {
        var seen = Set<ProjectToolRuleGate.Rule>()
        return rules.filter { seen.insert($0).inserted }
    }

    // MARK: - Command parsing

    /// Git verbs executed by one shell segment.
    ///
    /// - Input: tokenized shell segment.
    /// - Output: canonical verbs; scans every `git` occurrence so
    ///   `git add . && git checkout` cannot hide the second command.
    /// - What: skips global git flags (`-C`, `-c`, `--git-dir`, `--work-tree`)
    ///   before reading the subcommand.
    /// - Dependencies: `normalizedGitVerb`.
    package static func gitActions(in tokens: [String]) -> Set<String> {
        var result = Set<String>()
        var index = 0
        while index < tokens.count {
            let token = tokens[index].lowercased()
            guard token == "git" || token.hasSuffix("/git") || token == "git.exe" else {
                index += 1
                continue
            }
            var cursor = index + 1
            while cursor < tokens.count {
                let next = tokens[cursor]
                if next == "-C" || next == "-c" || next == "--git-dir" || next == "--work-tree" {
                    cursor += 2
                    continue
                }
                if next.hasPrefix("-") {
                    cursor += 1
                    continue
                }
                result.insert(normalizedGitVerb(next))
                break
            }
            index += 1
        }
        return result
    }
}
