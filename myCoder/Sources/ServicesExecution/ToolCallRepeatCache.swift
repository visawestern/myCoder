import Foundation

import MyCoderCore
import MyCoderStorage
/// Кэш идентичных tool-вызовов внутри одного пользовательского хода
/// (токен-экономия, owner 2026-12-08).
///
/// Модель иногда повторяет уже успешно выполненный вызов (не заметив
/// результат в спойлере или по инерции). Повтор того же вызова с теми же
/// аргументами, когда между ними не было мутации, не запускается второй
/// раз: модели возвращается сохранённый результат с пометкой. Любой
/// мутирующий вызов инвалидирует кэш, потому что состояние мира меняется.
package struct ToolCallRepeatCache {

    package init() {}

    // Swift String equality is canonically Unicode-equivalent. A physical
    // read result must be keyed by its exact serialized argument bytes.
    private var entries: [Data: String] = [:]

    /// A single host-observed local listing error; provider text cannot create it.
    package enum ReadEvidence: Equatable, Sendable {
        case missingQuotedListPath
    }

    package struct ExecutionTicket {
        fileprivate let owner: UUID
        fileprivate let revision: UUID
        fileprivate let id: UUID
        fileprivate let key: Data
    }

    package enum Admission {
        case execute(ExecutionTicket?)
        case repeatBlocked(String)
        case stale
    }

    // Independent of the existing successful-call cache. This records only a
    // consecutive sequence of physical typed ENOENTs for one literal argument.
    private var failureOwner: UUID?
    private var failureAccess: AccessLevel?
    private var failureRevision = UUID()
    private var failureKey: Data?
    private var failureBackgroundRevision: UUID?
    private var failureCount = 0
    private var pendingFailures: Set<UUID> = []
    package static let quotedPathHint = "The literal absolute-looking quoted directory path was reported missing. Preserve genuinely quoted filenames, but do not put shell quote characters inside a JSON path value. Correct the argument or ask the user if the target is unclear."

    /// - Input: a newly constructed runtime's immutable owner ID.
    /// - Output: none.
    /// - What: retires earlier failure observations without changing successful-call caching.
    /// - Dependencies: failure revision.
    package mutating func bind(ownerID: UUID) {
        guard failureOwner != ownerID else { return }
        failureOwner = ownerID
        failureAccess = nil
        clearFailureStreak()
    }

    /// - Input: runtime owner that observed a new user decision.
    /// - Output: none.
    /// - What: revokes only the quote-failure streak, never changes permissions.
    /// - Dependencies: failure revision.
    package mutating func invalidate(ownerID: UUID) {
        guard failureOwner == ownerID else { return }
        clearFailureStreak()
    }

    /// - Input: call actually approved again by the user and owner.
    /// - Output: none.
    /// - What: permits the normal retry path again after a positive verdict; grants no permissions.
    /// - Dependencies: quotedAbsoluteListKey.
    package mutating func allowExplicitRetry(_ call: WebToolCall, ownerID: UUID) {
        guard failureOwner == ownerID, Self.quotedAbsoluteListKey(call) != nil else { return }
        clearFailureStreak()
    }

    /// - Input: the current runtime owner and live access epoch.
    /// - Output: true only for this bound runtime.
    /// - What: verifies ownership before legacy cache replay. Access changes
    ///   retire the failure streak; successful-call caching is unchanged.
    /// - Dependencies: failure revision.
    package mutating func validateReplayOwner(ownerID: UUID, accessLevel: AccessLevel) -> Bool {
        guard failureOwner == ownerID else { return false }
        if failureAccess != accessLevel {
            failureAccess = accessLevel
            clearFailureStreak()
        }
        return true
    }

    /// - Input: already-approved call, owner, live access, verified local boundary and quiescent background revision.
    /// - Output: optional observation ticket, repeat denial, or stale owner.
    /// - What: denies only a third consecutive identical local quote-shaped listing
    ///   after two physical typed failures; a different action is progress.
    /// - Dependencies: byte-exact normalized key, failure revision.
    package mutating func admit(_ call: WebToolCall, ownerID: UUID, accessLevel: AccessLevel,
                                localFailureEligible: Bool, backgroundRevision: UUID?) -> Admission {
        guard validateReplayOwner(ownerID: ownerID, accessLevel: accessLevel) else { return .stale }
        guard localFailureEligible, let backgroundRevision,
              let key = Self.quotedAbsoluteListKey(call) else {
            clearFailureStreak()
            return .execute(nil)
        }
        if failureKey != key || failureBackgroundRevision != backgroundRevision {
            clearFailureStreak()
            failureKey = key
            failureBackgroundRevision = backgroundRevision
        }
        guard failureCount < 2 else {
            return .repeatBlocked("not executed: repeated local listing failed twice. " + Self.quotedPathHint)
        }
        // Do not retain unbounded outstanding receipts. An unobserved call is
        // ordinary execution and must not carry this streak into the future.
        guard pendingFailures.count < 128 else {
            clearFailureStreak()
            return .execute(nil)
        }
        let id = UUID()
        pendingFailures.insert(id)
        return .execute(ExecutionTicket(owner: ownerID, revision: failureRevision, id: id, key: key))
    }

    /// - Input: optional ticket, actual host evidence (nil for cached, denied, or other outcome), live access and quiescent background revision.
    /// - Output: none.
    /// - What: counts physical observations once and only under the current exact owner/key/revision;
    ///   any other completion retires the streak. Retired callbacks cannot repopulate a successor.
    /// - Dependencies: failure revision and typed dispatch evidence.
    package mutating func complete(_ ticket: ExecutionTicket?, evidence: ReadEvidence?,
                                   accessLevel: AccessLevel, backgroundRevision: UUID?) {
        guard let ticket, failureOwner == ticket.owner else { return }
        if failureAccess != accessLevel {
            failureAccess = accessLevel
            clearFailureStreak()
            return
        }
        guard ticket.revision == failureRevision, failureKey == ticket.key,
              pendingFailures.remove(ticket.id) != nil else { return }
        guard evidence == .missingQuotedListPath,
              let backgroundRevision, backgroundRevision == failureBackgroundRevision else {
            clearFailureStreak()
            return
        }
        failureCount = min(2, failureCount + 1)
    }

    /// - Input: a literal list_dir path from normalized, existing dispatch.
    /// - Output: true for a matching outer quote with / immediately inside.
    /// - What: recognizes only absolute-looking JSON paths with literal
    ///   shell quote bytes; does not remove them, rewrite paths, or approve retry.
    /// - Dependencies: none.
    package static func hasQuotedAbsolutePathShape(_ path: String) -> Bool {
        let bytes = path.utf8
        guard bytes.count >= 3, let first = bytes.first,
              first == 34 || first == 39,
              bytes.dropFirst().first == 47, bytes.last == first else { return false }
        return true
    }

    /// - Input: actual call from the existing local dispatch boundary.
    /// - Output: literal path only for qualifying non-MCP list_dir argument shape.
    /// - What: recognizes an observation candidate; the executor must still
    ///   independently prove its actual local boundary and host ENOENT.
    /// - Dependencies: canonicalTool, normalizedArguments.
    package static func quotedAbsoluteListPath(_ call: WebToolCall) -> String? {
        guard call.nativeMCPArguments == nil, canonicalTool(call) == .listDir,
              let path = WebToolProtocolEmulator.normalizedArguments(
                for: .listDir, from: call.arguments)["path"],
              hasQuotedAbsolutePathShape(path) else { return nil }
        return path
    }

    /// - Input: actual call.
    /// - Output: byte-exact existing normalized cache key for qualifying shape.
    /// - What: excludes MCP, successful reads, relative filenames, shell and all other actions.
    /// - Dependencies: quotedAbsoluteListPath, key.
    private static func quotedAbsoluteListKey(_ call: WebToolCall) -> Data? {
        guard quotedAbsoluteListPath(call) != nil else { return nil }
        return Data(key(for: call).utf8)
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: releases this observation epoch and every pending typed receipt;
    ///   leaves the existing successful-call cache untouched.
    /// - Dependencies: failure revision.
    private mutating func clearFailureStreak() {
        failureRevision = UUID()
        failureKey = nil
        failureBackgroundRevision = nil
        failureCount = 0
        pendingFailures.removeAll()
    }


    /// Тулы, чьё исполнение может изменить состояние: после них кэш пуст
    /// (их собственный результат при этом запоминается).
    package static let invalidatingTools: Set<WebEmulatedTool> = [
        .writeFile, .appendFile, .editFile, .runCommand,
        .gitCommit, .gitPush, .gitPull, .gitCheckout, .gitBranch, .gitInit,
        .todoWrite, .taskCreate, .taskUpdate, .task,
    ]

    /// Тулы, чей повтор с теми же аргументами законно даёт другой результат:
    /// команда (часы, сеть, файлы вне проекта), ожидание фоновой задачи,
    /// сеть и подагент. Их результат не запоминается (аудит 2026-12-11, F25).
    package static let uncacheableTools: Set<WebEmulatedTool> = [
        .runCommand, .waitBackground, .listBackground,
        .taskUpdate, .taskList, .todoWrite, .todoRead,
        .webFetch, .webSearch, .browserFetch, .task, .askUser,
    ]

    /// - Input: model tool call.
    /// - Output: cached result text, or nil when this exact call has not
    ///   already succeeded in this turn (or was invalidated by a mutation).
    /// - What: canonicalizes the call and looks up its repeat-cache key;
    ///   interactive questions are never served from cache.
    /// - Dependencies: `WebToolProtocolEmulator` canonicalization.
    package func cachedResult(for call: WebToolCall) -> String? {
        guard let tool = Self.canonicalTool(call),
              !Self.uncacheableTools.contains(tool) else { return nil }
        return entries[Data(Self.key(for: call).utf8)]
    }

    /// - Input: executed call and its result text.
    /// - Output: none (mutates the cache).
    /// - What: a mutating call clears prior entries first (state changed),
    ///   then the call's own result is memoized by repeat key, unless the
    ///   tool is uncacheable or the result is an error (a retry may succeed).
    /// - Dependencies: `WebToolProtocolEmulator` canonicalization.
    package mutating func record(call: WebToolCall, result: String) {
        guard let tool = Self.canonicalTool(call) else { return }
        if Self.invalidatingTools.contains(tool) {
            entries.removeAll()
        }
        guard !Self.uncacheableTools.contains(tool), !Self.isErrorResult(result) else { return }
        entries[Data(Self.key(for: call).utf8)] = result
    }

    /// - Input: tool result text.
    /// - Output: true for the executor's `error: …` results.
    /// - What: errors are never served from cache.
    /// - Dependencies: none.
    package static func isErrorResult(_ result: String) -> Bool {
        result.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().hasPrefix("error")
    }

    /// - Input: model tool call (any alias spelling).
    /// - Output: stable repeat key: canonical tool name + JSON of sorted
    ///   normalized arguments.
    /// - What: makes "Bash {command, background}" and "run_command" with the
    ///   same arguments collide into one key regardless of key order.
    /// - Dependencies: `WebToolProtocolEmulator` normalization.
    package static func key(for call: WebToolCall) -> String {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        let args: [String: String]
        if let tool = WebEmulatedTool(rawValue: canonical.name) {
            args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: canonical.arguments)
        } else {
            args = canonical.arguments
        }
        let data = (try? JSONSerialization.data(
            withJSONObject: args, options: [.sortedKeys])) ?? Data()
        return canonical.name + "|" + (String(data: data, encoding: .utf8) ?? "")
    }

    /// - Input: model tool call.
    /// - Output: canonical emulated tool, or nil for an unknown tool name.
    /// - What: resolves aliases through the same canonicalization the
    ///   executor uses, so cache identity matches execution identity.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalized`.
    package static func canonicalTool(_ call: WebToolCall) -> WebEmulatedTool? {
        WebEmulatedTool(rawValue: WebToolProtocolEmulator.canonicalized(call).name)
    }
}
