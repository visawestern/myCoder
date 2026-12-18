import Foundation

extension WebToolProtocolEmulator {
    /// Error feedback for a ```tool block whose JSON never parsed — live
    /// 2026-10-25: the host silently dropped a malformed call, the loop treated
    /// the response as a final answer and the model apologized instead of
    /// fixing its output. The returned text goes back to the model so it can
    /// re-emit a complete block; nil when every fenced block parsed.
    /// - Input: `responseText` — String
    /// - Output: String?
    /// - What: Error feedback for a ```tool block whose JSON never parsed — live 2026-10-25: the host silently dropped a malformed call, the loop treated the response as a final answer and the model apologized instead of fixing its output. The returned text goes back to the model so it can re-emit a complete block; nil when every fenced block parsed.
    /// - Dependencies: `Your`, `NOT`, `Re`, `COMPLETE`
    package static func malformedToolBlockFeedback(from responseText: String) -> String? {
        guard let malformed = malformedToolCall(from: responseText) else { return nil }
        return """
        Your previous tool call was NOT executed: \(malformed.problem). Re-emit the COMPLETE tool call block with valid arguments, then stop and wait for its result.
        """
    }

    /// Имя инструмента и причина, по которой ```tool блок не стал вызовом.
    /// Нужно, чтобы даже нераспознанный вызов попал под спойлер с причиной,
    /// а не исчез из чата молча.
    /// - Input: `responseText` — String
    /// - Output: (name: String, problem: String)?
    /// - What: Имя инструмента и причина, по которой ```tool блок не стал вызовом. Нужно, чтобы даже нераспознанный вызов попал под спойлер с причиной, а не исчез из чата молча.
    /// - Dependencies: `NSRegularExpression`, `FF5C`, `DSML`, `DSMLToolCallParser.parseCalls`, `ExtraToolCallFormatParsers.parseAll`
    package static func malformedToolCall(from responseText: String) -> (name: String, problem: String)? {
        let scanner = responseText as NSString
        let pattern = "```tool\\s*\\n(.*?)\\s*```"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let matches = regex.matches(in: responseText, range: NSRange(location: 0, length: scanner.length))
        for match in matches where match.numberOfRanges >= 2 {
            let block = scanner.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "\u{00A0}", with: " ")
            if parseSingleCall(block) != nil { continue }
            return (recoveredToolName(from: block) ?? "tool", describeJSONProblem(block))
        }

        // DSML/Anthropic: блок вызова присутствует, но не закрыт (поток
        // оборвался) — парсер его не принял, и вызов раньше исчезал молча.
        // Это тоже «прописанный, но не исполненный» вызов.
        let normalized = responseText.replacingOccurrences(of: "\u{FF5C}", with: "|")
        if normalized.contains("DSML| invoke") || normalized.contains("DSML invoke"),
           DSMLToolCallParser.parseCalls(from: responseText).isEmpty {
            return (firstAttributeValue("name", in: normalized) ?? "tool",
                    "incomplete or unclosed DSML invoke block")
        }
        if normalized.contains("<function_calls"), !normalized.contains("</function_calls"),
           ExtraToolCallFormatParsers.parseAll(from: responseText).isEmpty {
            return ("tool", "unclosed function_calls block")
        }
        if normalized.contains("<tool_use"), !normalized.contains("</tool_use"),
           ExtraToolCallFormatParsers.parseAll(from: responseText).isEmpty {
            return ("tool", "unclosed tool_use block")
        }
        if normalized.contains("<ernie:tool_call"), !normalized.contains("</ernie:tool_call") {
            return (firstAttributeValue("name", in: normalized) ?? "tool",
                    "unclosed ernie:tool_call wrapper")
        }
        // Голый pretty-JSON вызов, не разобравшийся ни строго, ни salvage'ем
        // (live 2026-12-10): драйвер должен отдать модели «переиздай», а не
        // показать сырой JSON финальным ответом.
        if let bare = unparseableBareToolCall(in: responseText) {
            return bare
        }
        return nil
    }

    /// - Input: response text.
    /// - Output: (name, problem) для первого канонического голого JSON-вызова, который не разобрался, или nil.
    /// - What: находит `{"name": "<канонический тул>"}`; вызовы внутри salvaged-диапазонов и успешно распаршенные пропускаются; обычный JSON с неизвестным именем не матчится.
    /// - Dependencies: `salvageBareWriteCalls`, `parseSingleCall`, `describeJSONProblem`, `balancedJSONObject`.
    package static func unparseableBareToolCall(in responseText: String) -> (name: String, problem: String)? {
        guard let regex = try? NSRegularExpression(pattern: "\\{\\s*\"name\"\\s*:\\s*\"([^\"]+)\"") else { return nil }
        let salvagedRanges = salvageBareWriteCalls(in: responseText).map(\.range)
        let ns = responseText as NSString
        for match in regex.matches(in: responseText, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 2 {
            guard let nameRange = Range(match.range(at: 1), in: responseText),
                  let canonical = canonicalToolName(String(responseText[nameRange])),
                  let objectRange = Range(match.range(at: 0), in: responseText),
                  !salvagedRanges.contains(where: { $0.contains(objectRange.lowerBound) })
            else { continue }
            let segment: String
            if let (_, next) = balancedJSONObject(in: responseText, from: objectRange.lowerBound) {
                segment = String(responseText[objectRange.lowerBound..<next])
            } else {
                segment = String(responseText[objectRange.lowerBound...].prefix(2000))
            }
            if parseSingleCall(segment) != nil { continue }
            return (canonical, describeJSONProblem(segment))
        }
        return nil
    }

    /// Первое значение атрибута `name="…"` в тексте (для имени инструмента
    /// из нераспознанного блока).
    /// - Input: `attribute` — String, `text` — String
    /// - Output: String?
    /// - What: Первое значение атрибута `name="…"` в тексте (для имени инструмента из нераспознанного блока).
    /// - Dependencies: `NSRegularExpression.escapedPattern`, `NSRegularExpression`
    package static func firstAttributeValue(_ attribute: String, in text: String) -> String? {
        let pattern = "\(NSRegularExpression.escapedPattern(for: attribute))\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text,
                                           range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges >= 2 else { return nil }
        return (text as NSString).substring(with: match.range(at: 1))
    }

    /// - Input: `block` — фрагмент JSON.
    /// - Output: человекочитаемое описание проблемы.
    /// - What: сканирует строки и скобки и находит незакрытое/лишнее.
    /// - Dependencies: нет.
    package static func describeJSONProblem(_ block: String) -> String {
        var inString = false
        var escaped = false
        var stack: [Character] = []
        for ch in block {
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                switch ch {
                case "\"": inString = true
                case "{": stack.append("}")
                case "[": stack.append("]")
                case "}", "]": if !stack.isEmpty { stack.removeLast() }
                default: break
                }
            }
        }
        if inString || escaped {
            return "its JSON string was not terminated (a quote was opened but never closed)"
        }
        if !stack.isEmpty {
            let plural = stack.count == 1 ? "" : "s"
            return "its JSON was unfinished (\(stack.count) closing bracket\(plural) missing)"
        }
        return "its JSON was invalid"
    }

    /// Stringify one JSON scalar arg. Live 2026-09-12: a naive "\(v)" turned
    /// every non-string into garbage — first the literal text "\(v)"
    /// (escaped backslash, offset ignored 3×), then — after unescaping —
    /// JSON `true` into "1" (NSNumber description), silently disabling
    /// staged/addAll/create. JSON booleans canonicalize to "true"/"false";
    /// numbers stringify. NOTE: this comment renders "\(v)" with a single
    /// backslash; the historical bug had two.
    /// - Input: `v` — Any
    /// - Output: String
    /// - What: Stringify one JSON scalar arg. Live 2026-09-12: a naive "\(v)" turned every non-string into garbage — first the literal text "\(v)" (escaped backslash, offset ignored 3×), then — after unescaping — JSON `true` into "1" (NSNumber description), silently disabling staged/addAll/create. JSON booleans canonicalize to "true"/"false"; numbers stringify. NOTE: this comment renders "\(v)" with a single backslash; the historical bug had two.
    /// - Dependencies: `NSNumber`, `CFGetTypeID`, `CFBooleanGetTypeID`, `NSArray`, `NSDictionary`, `JSONSerialization.data`
    package static func jsonScalarString(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue ? "true" : "false"
        }
        // A scalar `NSNumber` (int/double) stringifies plainly. But a
        // NON-scalar (array/object) must become JSON, NOT OpenStep plist:
        // `"\(v)"` produced `(...)`/`{ k = v; }`, which myCoder's own
        // `todo_write` (and any other JSON-expecting tool) then rejected as
        // invalid JSON. `todos` is an array of objects — keep it JSON.
        if v is NSArray || v is NSDictionary {
            if let data = try? JSONSerialization.data(withJSONObject: v, options: []),
               let json = String(data: data, encoding: .utf8) {
                return json
            }
        }
        return "\(v)"
    }

    /// Tolerant boolean flag for tool args from any syntax (JSON true,
    /// short-XML staged=true, informal staged=1): "true"/"1"/"yes".
    /// - Input: `value` — String?
    /// - Output: Bool
    /// - What: Tolerant boolean flag for tool args from any syntax (JSON true, short-XML staged=true, informal staged=1): "true"/"1"/"yes".
    /// - Dependencies: нет
    package static func isTruthyFlag(_ value: String?) -> Bool {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return v == "true" || v == "1" || v == "yes"
    }

    /// Complete-but-unfenced JSON tool calls (audit 2026-09-08, Qwen live):
    /// the model writes `{"name": "list_dir", "args": {"path": "."}}` plainly
    /// in the answer (sometimes with NBSP instead of spaces, sometimes with a
    /// stray `tool\n1\n` prefix) and no ```tool fence survives the stream.
    /// Balanced-brace scan finds each object; parseSingleCall validates it.
    /// - Input: `text` — String
    /// - Output: [WebToolCall]
    /// - What: Complete-but-unfenced JSON tool calls (audit 2026-09-08, Qwen live): the model writes `{"name": "list_dir", "args": {"path": "."}}` plainly in the answer (sometimes with NBSP instead of spaces, sometimes with a stray `tool\n1\n` prefix) and no ```tool fence survives the stream. Balanced-brace scan finds each object; parseSingleCall validates it.
    /// - Dependencies: `WebToolCall`, `NSRegularExpression`, `Index`, `WebVendorErrorPlaceholderLogic.isErrorPlaceholder`, `JSONSerialization.data`, `AccessLevel`
    package static func parseUnfencedJSONToolCalls(from text: String) -> [WebToolCall] {
        let normalized = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        // Live (stepfun 2026-12-08): models pretty-print with spaces and
        // newlines — `{ "name" : … }`, `{\n "name": …}` — a literal `{"name"`
        // search missed every such call and only the truncated-stub detector
        // fired, mangling arguments across neighbouring calls.
        guard let nameRegex = try? NSRegularExpression(pattern: "\\{\\s*\"name\"\\s*:"),
              let firstMatch = nameRegex.firstMatch(
                in: normalized,
                range: NSRange(location: 0, length: (normalized as NSString).length)),
              let start = Range(firstMatch.range, in: normalized) else { return [] }
        var calls: [WebToolCall] = []
        var searchStart = start.lowerBound
        while let openRange = normalized.range(of: "{", range: searchStart..<normalized.endIndex) {
            // Несбалансированная прозаическая `{` не должна хоронить позже идущие вызовы.
            guard let (object, next) = balancedJSONObject(in: normalized, from: openRange.lowerBound) else {
                searchStart = normalized.index(after: openRange.lowerBound)
                continue
            }
            if let call = parseSingleCall(object) {
                calls.append(call)
            }
            searchStart = next
        }
        // Толерантный добор: pretty-JSON write-вызов с сырыми переносами и
        // неэкранированными кавычками в content строгий парсер не берёт
        // (live 2026-12-10: сырой JSON утекал в пузырь и не исполнялся).
        for salvaged in salvageBareWriteCalls(in: normalized) {
            let exists = calls.contains {
                $0.name == salvaged.call.name
                    && $0.arguments["path"] == salvaged.call.arguments["path"]
            }
            if !exists { calls.append(salvaged.call) }
        }
        return calls
    }

    /// Извлечь первый сбалансированный `{ … }` объект, начиная с `start`,
    /// вернуть его текст и индекс сразу после него (nil при разбалансировке).
    /// - Input: `text` — String, `start` — String.Index
    /// - Output: (String, String.Index)?
    /// - What: Извлечь первый сбалансированный `{ … }` объект, начиная с `start`, вернуть его текст и индекс сразу после него (nil при разбалансировке).
    /// - Dependencies: `Index`
    package static func balancedJSONObject(in text: String, from start: String.Index) -> (String, String.Index)? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let ch = text[index]
            if escaped { escaped = false }
            else if ch == "\\" && inString { escaped = true }
            else if ch == "\"" { inString.toggle() }
            else if !inString {
                if ch == "{" { depth += 1 }
                if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return (String(text[start...index]), text.index(after: index))
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// True when a response contains no tool call → the model produced a final answer.
    /// Audit 2026-09-09 (Qwen live): a vendor ERROR placeholder ("The current
    /// content is empty, please regenerate.") contains no tool call either,
    /// but it is a failed generation, never a final answer.
    /// - Input: `responseText` — String
    /// - Output: Bool
    /// - What: True when a response contains no tool call → the model produced a final answer. Audit 2026-09-09 (Qwen live): a vendor ERROR placeholder ("The current content is empty, please regenerate.") contains no tool call either, but it is a failed generation, never a final answer.
    /// - Dependencies: `WebVendorErrorPlaceholderLogic.isErrorPlaceholder`
    package static func isFinalResponse(_ responseText: String) -> Bool {
        guard !WebVendorErrorPlaceholderLogic.isErrorPlaceholder(responseText) else { return false }
        return parseToolCalls(from: responseText).isEmpty
    }

    /// Собрать результаты НЕСКОЛЬКИХ вызовов одного ответа модели в один блок:
    /// модель получает их одним сообщением, а не отдельным запросом на вызов.
    /// - Input: `results` — [(name: String, result: String)]
    /// - Output: String
    /// - What: Собрать результаты НЕСКОЛЬКИХ вызовов одного ответа модели в один блок: модель получает их одним сообщением, а не отдельным запросом на вызов.
    /// - Dependencies: нет
    package static func formatToolResults(_ results: [(name: String, result: String)]) -> String {
        results.map { formatToolResult(name: $0.name, result: $0.result) }
            .joined(separator: "\n")
    }

    /// Format a tool result to send back to the web chat as the next message
    /// (plan Блок 2 п.14).
    /// - Input: `name` — String, `result` — String
    /// - Output: String
    /// - What: Format a tool result to send back to the web chat as the next message (plan Блок 2 п.14).
    /// - Dependencies: нет
    package static func formatToolResult(name: String, result: String) -> String {
        """
        ```tool_result
        {"name": "\(name)", "result": \(jsonEncoded(result))}
        ```
        """
    }

    /// - Input: `s`.
    /// - Output: JSON-строка в кавычках (внутренность массива).
    /// - What: сериализует и срезает `[` `]`.
    /// - Dependencies: `JSONSerialization`.
    package static func jsonEncoded(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        // Extract the inner string with quotes from ["..."] → "..."
        if let str = String(data: data, encoding: .utf8) {
            let trimmed = str.dropFirst().dropLast()   // remove [ ]
            return String(trimmed)
        }
        return "\"\(s)\""
    }

    /// Whether the agentic loop should stop (plan Блок 2 п.17): either the model
    /// gave a final answer or the iteration limit is reached.
    /// - Input: `iteration` — Int, `maxIterations` — Int, `lastResponse` — String
    /// - Output: Bool
    /// - What: Whether the agentic loop should stop (plan Блок 2 п.17): either the model gave a final answer or the iteration limit is reached.
    /// - Dependencies: нет
    package static func shouldStopLoop(iteration: Int, maxIterations: Int, lastResponse: String) -> Bool {
        iteration >= maxIterations || isFinalResponse(lastResponse)
    }

    /// Validate a tool call's arguments before executing (plan Блок 2 п.18):
    /// paths must stay within the project root UNLESS accessLevel allows broader access;
    /// destructive tools flagged. Returns `nil` when valid, or the specific validation error.
    ///
    /// `grantedRoots` are folders the user explicitly allowed access to after
    /// an out-of-project request — a path inside one of them is valid.
    /// - Input: `call` — WebToolCall, `projectRoot` — String, `accessLevel` — AccessLevel, `grantedRoots` — [String]
    /// - Output: WebToolValidationError?
    /// - What: Validate a tool call's arguments before executing (plan Блок 2 п.18): paths must stay within the project root UNLESS accessLevel allows broader access; destructive tools flagged. Returns `nil` when valid, or the specific validation error.
    /// - Dependencies: `WebToolCall`, `AccessLevel`, `WebToolValidationError`, `WebEmulatedTool`, `WebToolSchemaValidator.violation`, `PlanWorkspacePath.isVirtual`
    package static func validate(_ call: WebToolCall,
                         projectRoot: String,
                         accessLevel: AccessLevel = .askBeforeChanges,
                         grantedRoots: [String] = []) -> WebToolValidationError? {
        let call = canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else {
            return .unknownTool(call.name)
        }
        if call.arguments["__mycoder_truncated"] == nil,
           let violation = WebToolSchemaValidator.violation(for: tool, arguments: call.arguments) {
            return .invalidArguments(violation)
        }
        // Path boundary check is now permission-based, not hard restriction.
        // At .fullAccess, any path is allowed. At lower levels, restrict to project root.
        if accessLevel != .fullAccess,
           let path = call.arguments["path"],
           !PlanWorkspacePath.isVirtual(path),
           !OutOfProjectAccessLogic.isAccessible(
               path: path,
               projectRoot: projectRoot,
               grantedRoots: grantedRoots
           ) {
            return .pathEscapesProject(path)
        }
        return nil
    }

    /// Text returned to the model when a tool call fails validation or JSON
    /// parsing. It carries both the error and the correct call syntax for that
    /// tool (user directive 2026-10-29), so the model can retry with valid
    /// JSON instead of guessing. Unknown tools have no schema — only the error
    /// is returned.
    /// - Input: `error` — WebToolValidationError, `callName` — String
    /// - Output: String
    /// - What: Text returned to the model when a tool call fails validation or JSON parsing. It carries both the error and the correct call syntax for that tool (user directive 2026-10-29), so the model can retry with valid JSON instead of guessing. Unknown tools have no schema — only the error is returned.
    /// - Dependencies: `WebToolValidationError`, `WebEmulatedTool`
    package static func validationResultText(
        for error: WebToolValidationError,
        callName: String
    ) -> String {
        let base = "validation error: \(error)"
        guard let canonical = canonicalToolName(callName),
              let tool = WebEmulatedTool(rawValue: canonical) else {
            return base
        }
        return base + "\nCorrect call syntax:\n```tool\n\(tool.rawValue) \(tool.argumentSchema)\n```"
    }

    /// - Input: `call`.
    /// - Output: true, если инструмент требует подтверждения.
    /// - What: канонизирует имя и проверяет по списку опасных тулов.
    /// - Dependencies: `canonicalized`, `WebEmulatedTool`.
    package static func requiresApproval(_ call: WebToolCall) -> Bool {
        switch WebEmulatedTool(rawValue: canonicalized(call).name) {
        case .writeFile, .appendFile, .editFile, .todoWrite, .taskCreate, .taskUpdate,
             .gitBranch, .gitCheckout, .gitCommit, .gitPush, .gitPull,
             .runCommand, .task:
            return true
        default:
            return false
        }
    }

    /// - Input: путь и корень.
    /// - Output: true, если путь внутри корня.
    /// - What: резолвит оба пути и сравнивает префикс.
    /// - Dependencies: `resolvedPath`.
    package static func isPathInsideRoot(_ path: String, root: String) -> Bool {
        let normalizedRoot = resolvedPath(root)
        let candidate: String
        if path.hasPrefix("/") {
            candidate = resolvedPath(path)
        } else {
            candidate = resolvedPath(URL(fileURLWithPath: root).appendingPathComponent(path).path)
        }
        return candidate == normalizedRoot || candidate.hasPrefix(normalizedRoot + "/")
    }

    /// Resolve symlinks so a symlink placed inside the project root cannot
    /// escape the root check and point at, e.g., /etc/passwd (audit ARCH-06).
    /// Strategy: (1) `realpath` for existing paths; (2) lexical `..`/`.`
    /// resolution + `realpath` for write-targets whose only missing component
    /// is the file itself; (3) as a last resort resolve the longest EXISTING
    /// ancestor via realpath and append the missing tail. `..` must be
    /// resolved lexically first — `URL.deletingLastPathComponent()` is a
    /// no-op on a trailing `..`, which made an earlier walk-up spin forever.
    /// - Input: `path` — String
    /// - Output: String
    /// - What: Resolve symlinks so a symlink placed inside the project root cannot escape the root check and point at, e.g., /etc/passwd (audit ARCH-06). Strategy: (1) `realpath` for existing paths; (2) lexical `..`/`.` resolution + `realpath` for write-targets whose only missing component is the file itself; (3) as a last resort resolve the longest EXISTING ancestor via realpath and append the missing tail. `..` must be resolved lexically first — `URL.deletingLastPathComponent()` is a no-op on a trailing `..`, which made an earlier walk-up spin forever.
    /// - Dependencies: `CChar`, `PATH_MAX`
    package static func resolvedPath(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if path.withCString({ realpath($0, &buffer) }) != nil {
            return String(cString: buffer)
        }
        let lexical = lexicallyResolved(path)
        if lexical.withCString({ realpath($0, &buffer) }) != nil {
            return String(cString: buffer)
        }
        // Split into the longest existing ancestor + missing tail.
        var components = Array(
            URL(fileURLWithPath: lexical).pathComponents.filter { $0 != "/" && !$0.isEmpty }
        )
        var missingTail: [String] = []
        var resolvedAncestor: String?
        while !components.isEmpty {
            let ancestor = "/" + components.joined(separator: "/")
            if ancestor.withCString({ realpath($0, &buffer) }) != nil {
                resolvedAncestor = String(cString: buffer)
                break
            }
            missingTail.insert(components.removeLast(), at: 0)
        }
        if let resolvedAncestor {
            let trimmed = resolvedAncestor == "/" ? "" : resolvedAncestor
            return missingTail.isEmpty ? resolvedAncestor : trimmed + "/" + missingTail.joined(separator: "/")
        }
        return lexical
    }

    /// Textual resolution of `.`/`..` without touching the filesystem.
    /// - Input: `path` — String
    /// - Output: String
    /// - What: Textual resolution of `.`/`..` without touching the filesystem.
    /// - Dependencies: нет
    package static func lexicallyResolved(_ path: String) -> String {
        let components = URL(fileURLWithPath: path).pathComponents
        var stack: [String] = []
        for component in components {
            switch component {
            case "..":
                if !stack.isEmpty { stack.removeLast() }
            case ".", "", "/":
                continue
            default:
                stack.append(component)
            }
        }
        return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
    }
}
