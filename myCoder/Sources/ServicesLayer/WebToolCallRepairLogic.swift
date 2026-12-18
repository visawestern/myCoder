import Foundation

import MyCoderCore
import MyCoderStorage
/// Stage-2 syntax repair for ambiguous or malformed tool-call blocks
/// (directive 2026-11-13, план п.8).
///
/// Purpose: deterministic parsers and `WebToolSchemaValidator` run first
/// without touching any model. Only when a response contains a tool-looking
/// block that failed deterministic parsing does this helper ask the internal
/// model (`InternalModelRunner`) to rewrite ONLY the syntax into canonical
/// ```tool JSON — never to decide execution or run tools itself.
///
/// Input: raw response text and an injectable completion closure (defaulting
/// to `InternalModelRunner.complete`).
/// Output: parsed `[WebToolCall]` if repair succeeded, otherwise `nil` (for
/// plain prose, already-parsed calls, or when the model emits no valid calls).
/// Dependencies: `WebToolProtocolEmulator`, `InternalModelRunner`.
package enum WebToolCallRepairLogic {

    package static let repairTimeout: TimeInterval = 45

    /// Repair syntax of an ambiguous/unparseable tool block via the internal model.
    ///
    /// Input: raw assistant response text + optional completion override for tests.
    /// Output: non-empty repaired `[WebToolCall]`, or `nil` when no repair is
    /// needed (plain prose or deterministic parse already succeeded) or failed.
    /// What: untraced variant of `tracedRepair` (no console lines, no
    /// `finish_reason` gate).
    /// Dependencies: `WebToolProtocolEmulator`, `InternalModelRunner`.
    package static func tryRepair(
        responseText: String,
        completion: ([DirectChatMessage]) async throws -> String = WebToolCallRepairLogic.internalModelCompletion
    ) async -> [WebToolCall]? {
        guard needsRepair(responseText) else { return nil }
        let calls = await attemptRepair(responseText: responseText, completion: completion).calls
        return calls.isEmpty ? nil : calls
    }

    /// Repair with console lines (book item 2.4): start, result, duration.
    ///
    /// - Input: raw response, its `finish_reason`, the turn's repair context
    ///   and an optional completion override for tests.
    /// - Output: the repair outcome; `.skippedCutByOutputLimit` when the reply
    ///   was cut by the output limit (the model is NOT called: the block is
    ///   known to be incomplete), `.notNeeded` when there is nothing to repair.
    /// - What: `ToolCallRepairTrace.run` around `attemptRepair`.
    /// - Dependencies: `ToolCallRepairTrace`, `needsRepair`, `attemptRepair`.
    package static func tracedRepair(
        responseText: String,
        finishReason: String?,
        context: ToolCallRepairContext,
        completion: ([DirectChatMessage]) async throws -> String = WebToolCallRepairLogic.internalModelCompletion
    ) async -> ToolCallRepairOutcome {
        await ToolCallRepairTrace.run(
            stage: .internalModel,
            wantsRepair: needsRepair(responseText),
            finishReason: finishReason,
            timeout: repairTimeout,
            context: context
        ) {
            await attemptRepair(responseText: responseText, completion: completion)
        }
    }

    /// - Input: raw response text.
    /// - Output: true when deterministic parsing found no call but the text
    ///   still looks like a tool-call attempt.
    /// - What: the only case where the internal model is worth asking.
    /// - Dependencies: `WebToolProtocolEmulator`, `looksLikeToolCallAttempt`.
    package static func needsRepair(_ responseText: String) -> Bool {
        guard !IncompleteToolCallLogic.hasUnclosedObject(in: responseText) else { return false }
        // Stage 1 already succeeded — never invoke the model.
        guard WebToolProtocolEmulator.parseToolCalls(from: responseText).isEmpty else { return false }
        // Plain prose must never trigger a model repair call.
        return looksLikeToolCallAttempt(responseText)
    }

    /// - Input: raw response text and the completion closure.
    /// - Output: `.repaired` with the calls, `.noCalls`, `.timedOut` or `.failed`.
    /// - What: one request to the repair model; the caller already decided
    ///   that a repair is needed.
    /// - Dependencies: `repairMessages`, `ToolCallRepairTrace.outcome(for:)`.
    package static func attemptRepair(
        responseText: String,
        completion: ([DirectChatMessage]) async throws -> String
    ) async -> ToolCallRepairOutcome {
        let raw: String
        do {
            raw = try await completion(repairMessages(for: responseText))
        } catch {
            return ToolCallRepairTrace.outcome(for: error)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .noCalls }
        guard !IncompleteToolCallLogic.hasUnclosedObject(in: trimmed) else { return .noCalls }
        let repaired = WebToolProtocolEmulator.parseToolCalls(from: trimmed)
        guard !repaired.contains(where: { $0.arguments["__mycoder_truncated"] != nil }) else { return .noCalls }
        return repaired.isEmpty ? .noCalls : .repaired(repaired)
    }

    /// - Input: repair messages.
    /// - Output: the internal model's answer.
    /// - What: production completion with the unchanged `repairTimeout`.
    /// - Dependencies: `InternalModelRunner.complete`.
    package static func internalModelCompletion(_ messages: [DirectChatMessage]) async throws -> String {
        try await InternalModelRunner.complete(messages: messages, timeout: repairTimeout)
    }

    /// True only when `text` contains a recognizable tool-call wrapper or marker
    /// (fenced ` ```tool `, XML/DSML/ERNIE/Anthropic tags, `[tool call: ...]`, etc.).
    /// - Input: `text` — String
    /// - Output: Bool
    /// - What: True only when `text` contains a recognizable tool-call wrapper or marker (fenced ` ```tool `, XML/DSML/ERNIE/Anthropic tags, `[tool call: ...]`, etc.).
    /// - Dependencies: нет
    package static func looksLikeToolCallAttempt(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "```tool",
            "<tool_call",
            "<ernie:tool_call",
            "<function_calls",
            "<function_call",
            "<tool_use",
            "<invoke",
            "dsml| invoke",
            "dsml｜ invoke",
            "dsml invoke",
            "[tool call:",
            "<tool_name>",
            "⟨tool_name⟩"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// - Input: `rawResponse` — ответ с битым блоком вызова.
    /// - Output: сообщения для модели-ремонтника.
    /// - What: формирует system-инструкцию и user-сообщение с исходным ответом.
    /// - Dependencies: `WebEmulatedTool`, `DirectChatMessage`.
    private static func repairMessages(for rawResponse: String) -> [DirectChatMessage] {
        let toolNames = WebEmulatedTool.allCases.map(\.rawValue).joined(separator: ", ")
        let system = """
        You are a strict syntax repairer. Convert the broken or non-standard tool call block in the user message into valid ```tool JSON blocks ONLY, preserving the exact tool name and arguments.
        Format:
        ```tool
        {"name": "<tool_name>", "args": { ... }}
        ```
        Known tool names: \(toolNames).
        If there is no tool call intent, reply with NONE. Do not explain or add prose.
        """
        return [
            DirectChatMessage(role: "system", content: system),
            DirectChatMessage(role: "user", content: rawResponse)
        ]
    }
}
