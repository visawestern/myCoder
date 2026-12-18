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
    /// - Input: `timeline` — [MessagePartContent], `answer` — String
    /// - Output: [MessagePartContent]
    /// - What: Direct OpenAI-compatible providers stream one reasoning block per API request, and a single request can execute several tool calls. The turn is therefore a timeline: reasoning of iteration N, then iteration N's calls, then iteration N+1's reasoning, and only at the very end the answer. Merging every reasoning block above every call (the previous behaviour) destroyed the order the user needs to follow the model's train of thought.
    /// - Dependencies: `MessagePartContent`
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
    /// - Input: `timeline` — [MessagePartContent], `reasoning` — String?, `answer` — String
    /// - Output: [MessagePartContent]
    /// - What: Live update while a direct iteration is still streaming: the completed timeline first (previous reasoning + calls), then the reasoning of the iteration that is currently arriving, then its answer text.
    /// - Dependencies: `MessagePartContent`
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
    /// - Input: `reasoning` — String?, `toolParts` — [MessagePartContent], `answer` — String
    /// - Output: [MessagePartContent]
    /// - What: Direct OpenAI-compatible providers used to merge the whole thinking channel into one block on top of every call. Kept for the single-shot path (no tool loop), where there is no timeline to preserve.
    /// - Dependencies: `MessagePartContent`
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

    /// Префикс заметок о повторах запроса: только они начинаются с «⚠︎»
    /// (owner 2026-12-15: исчерпанный лимит провайдера виден в чате,
    /// а не только в консоли/status-строке).
    package static let retryNotePrefix = "⚠︎"

    /// Является ли текст заметкой о повторе запроса.
    ///
    /// - Input: `text` — текст части `.orchestratorNote`.
    /// - Output: true для заметок повторов.
    /// - What: единый маркер для вставки/сохранения retry-заметок.
    /// - Dependencies: нет.
    package static func isRetryNote(_ text: String) -> Bool {
        text.hasPrefix(retryNotePrefix)
    }

    /// Поставить/обновить заметку о повторе в сообщении хода.
    ///
    /// - Input: `parts` — текущие части; `text` — новый текст повтора.
    /// - Output: части с одной retry-заметкой (последним текстом повтора).
    /// - What: первая заметка добавляется в конец, последующие повторы
    ///   заменяют её текст на месте — десять попыток не плодят десять строк.
    /// - Dependencies: нет.
    package static func upsertRetryNote(_ parts: [MessagePartContent], text: String) -> [MessagePartContent] {
        var result = parts
        if let index = result.lastIndex(where: { part in
            if case .orchestratorNote(let note) = part { return isRetryNote(note) }
            return false
        }) {
            result[index] = .orchestratorNote(text)
        } else {
            result.append(.orchestratorNote(text))
        }
        return result
    }

    /// Сохранить retry-заметку при перезаписи частей таймлайна.
    ///
    /// - Input: `existing` — текущие части; `replacement` — новый набор.
    /// - Output: части с перенесённой заметкой перед финальным текстом.
    /// - What: стриминг/финал заменяют `parts` целиком; без переноса
    ///   заметка о повторах исчезала с первым же токеном ответа.
    /// - Dependencies: нет.
    package static func preservingRetryNotes(
        from existing: [MessagePartContent],
        into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        let existingTexts = Set(existing.compactMap { part -> String? in
            if case .orchestratorNote(let note) = part, isRetryNote(note) { return note }
            return nil
        })
        let replacementTexts = Set(replacement.compactMap { part -> String? in
            if case .orchestratorNote(let note) = part, isRetryNote(note) { return note }
            return nil
        })
        let missing = existingTexts.subtracting(replacementTexts).sorted()
        guard !missing.isEmpty else { return replacement }
        var result = replacement
        let notes = missing.map { MessagePartContent.orchestratorNote($0) }
        if let textIndex = result.lastIndex(where: { part in
            if case .text = part { return true }
            return false
        }) {
            result.insert(contentsOf: notes, at: textIndex)
        } else {
            result.append(contentsOf: notes)
        }
        return result
    }

    /// - Input: `answer`; `parts` — накопитель частей.
    /// - Output: нет (мутирует `parts`).
    /// - What: не дублирует последнюю текстовую часть и чистит протокольные блоки из ответа.
    /// - Dependencies: `MessagePartContent`, очистка протоколов.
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
