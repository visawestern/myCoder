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

    private var entries: [String: String] = [:]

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
        return entries[Self.key(for: call)]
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
        entries[Self.key(for: call)] = result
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
