import Foundation

import MyCoderCore
import MyCoderStorage
/// Builds the display parts of an assistant turn for the local tool-loop
/// providers.
///
/// These paths used to store only reasoning and tool-call parts. The answer
/// text lived in `content` alone, which the row renders *before* the parts
/// flow — so a finished reply showed the answer first and its reasoning block
/// underneath (the user reported reasoning "at the very end"). The answer is
/// now a real text part placed after the turn's calls, and reasoning stays
/// where it happened.
package enum AssistantTurnPartsLogic {

    /// Direct OpenAI-compatible providers stream one reasoning block per API
    /// request, and a single request can execute several tool calls. The turn
    /// is therefore a timeline: reasoning of iteration N, then iteration N's
    /// calls, then iteration N+1's reasoning, and only at the very end the
    /// answer. Merging every reasoning block above every call (the previous
    /// behaviour) destroyed the order the user needs to follow the model's
    /// train of thought.
    package static func directTimelineParts(
        timeline: [MessagePartContent],
        answer: String
    ) -> [MessagePartContent] {
        var parts = timeline
        appendAnswer(answer, to: &parts)
        return parts
    }

    /// Live update while a direct iteration is still streaming: the completed
    /// timeline first (previous reasoning + calls), then the reasoning of the
    /// iteration that is currently arriving, then its answer text.
    package static func directStreamingParts(
        timeline: [MessagePartContent],
        reasoning: String?,
        answer: String
    ) -> [MessagePartContent] {
        var parts = timeline
        if let reasoning, !reasoning.isEmpty {
            parts.append(.reasoning(reasoning))
        }
        appendAnswer(answer, to: &parts)
        return parts
    }

    /// Direct OpenAI-compatible providers used to merge the whole thinking
    /// channel into one block on top of every call. Kept for the single-shot
    /// path (no tool loop), where there is no timeline to preserve.
    package static func directParts(
        reasoning: String?,
        toolParts: [MessagePartContent],
        answer: String
    ) -> [MessagePartContent] {
        directTimelineParts(
            timeline: (reasoning.map { $0.isEmpty ? [] : [.reasoning($0)] } ?? []) + toolParts,
            answer: answer
        )
    }

    private static func appendAnswer(_ answer: String, to parts: inout [MessagePartContent]) {
        guard !answer.isEmpty else { return }
        // Never duplicate the same answer when a provider already supplied a
        // text part (or an interrupted turn is resumed).
        if case .text(let last)? = parts.last, last == answer { return }
        var display = answer
        // Tool calls are already represented as their own parts (spoilers).
        // Чистим ВСЕ протоколы (```tool, DSML, Anthropic, function_call) и
        // служебные статусы: иначе сырой блок вызова дублирует спойлер в
        // тексте ответа (живой дефект 2026-11-09: DSML + «⏳ Running tools...»).
        display = ToolProtocolStripping.visibleText(from: display)
        guard !display.isEmpty else { return }
        parts.append(.text(display))
    }
}
