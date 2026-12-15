import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The direct tool loops persisted reasoning and tool parts but kept
/// the answer only in `content`, which the row renders above the parts — a
/// finished reply showed its reasoning block at the very end (user report
/// 2026-10-29). These tests pin the display order.
@MainActor
@Suite("Порядок блоков ответа ассистента")
struct AssistantTurnPartsLogicTests {

    private func kinds(_ parts: [MessagePartContent]) -> [String] {
        parts.map { part in
            switch part {
            case .text: return "text"
            case .reasoning: return "reasoning"
            case .toolCall(let name, _, _, _): return "tool:\(name)"
            case .stepStart: return "stepStart"
            case .stepFinish: return "stepFinish"
            case .compiledContext: return "context"
            case .image: return "image"
            case .routeInfo: return "route"
            case .orchestratorNote: return "orchestratorNote"
            case .contextAssembly: return "contextAssembly"
            }
        }
    }

    @Test("Прямой маршрут: рассуждение сверху, тулы по порядку, ответ в конце")
    func directPartsKeepChronologicalOrder() {
        let parts = AssistantTurnPartsLogic.directParts(
            reasoning: "думаю",
            toolParts: [
                .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1"),
                .toolCall(name: "edit", args: "{}", result: "ok", callID: "c2")
            ],
            answer: "готово"
        )
        #expect(kinds(parts) == ["reasoning", "tool:read_file", "tool:edit", "text"])
    }

    @Test("Прямой маршрут без рассуждения: сначала вызовы, затем ответ")
    func directPartsWithoutReasoning() {
        let parts = AssistantTurnPartsLogic.directParts(
            reasoning: nil,
            toolParts: [.toolCall(name: "read_file", args: "{}", result: nil, callID: "c1")],
            answer: "ответ"
        )
        #expect(kinds(parts) == ["tool:read_file", "text"])
    }

    @Test("Ответ не дублируется, если текстовая часть уже есть")
    func answerIsNotDuplicated() {
        let parts = AssistantTurnPartsLogic.directTimelineParts(
            timeline: [.text("итог")],
            answer: "итог"
        )
        #expect(kinds(parts) == ["text"])
    }

    @Test("Старые сообщения без text-части не показывают ответ над рассуждением")
    func legacyMessageGetsTextPartAtTheEnd() {
        let parts = MessageRowPartsLogic.displayParts(
            parts: [.reasoning("думаю")],
            content: "старый ответ"
        )
        #expect(kinds(parts) == ["reasoning", "text"])
    }

    @Test("Существующая text-часть не дублируется фолбэком")
    func existingTextPartIsKept() {
        let original: [MessagePartContent] = [.reasoning("думаю"), .text("ответ")]
        let parts = MessageRowPartsLogic.displayParts(parts: original, content: "ответ")
        #expect(kinds(parts) == ["reasoning", "text"])
    }

    @Test("Пустой контент не добавляет пустую text-часть")
    func emptyContentAddsNothing() {
        let parts = MessageRowPartsLogic.displayParts(parts: [.reasoning("думаю")], content: "")
        #expect(kinds(parts) == ["reasoning"])
    }

    // MARK: - Edge branches (coverage 2026-11-24)

    @Test("streaming: пустое reasoning не добавляет block, непустое — добавляет")
    func streamingReasoningEdges() {
        let noReasoning = AssistantTurnPartsLogic.directStreamingParts(
            timeline: [.toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1")],
            reasoning: "", answer: "готово")
        #expect(kinds(noReasoning) == ["tool:read_file", "text"])

        let withReasoning = AssistantTurnPartsLogic.directStreamingParts(
            timeline: [], reasoning: "думаю", answer: "готово")
        #expect(kinds(withReasoning) == ["reasoning", "text"])
    }

    @Test("ответ, состоящий только из tool-протокола, не добавляет text-часть")
    func toolOnlyAnswerAddsNothing() {
        let parts = AssistantTurnPartsLogic.directTimelineParts(
            timeline: [.reasoning("думаю")],
            answer: "```tool\n{\"name\":\"read_file\",\"args\":{}}\n```")
        #expect(kinds(parts) == ["reasoning"])
    }

    @Test("пустое reasoning в directParts не создаёт block")
    func emptyReasoningInDirectParts() {
        let parts = AssistantTurnPartsLogic.directParts(reasoning: "", toolParts: [], answer: "готово")
        #expect(kinds(parts) == ["text"])
    }

    // MARK: - Retry notes (owner 2026-12-15: лимиты/повторы — в чат)

    @Test("upsertRetryNote: первая заметка добавляется, следующая заменяет её")
    func upsertRetryNote() {
        var parts: [MessagePartContent] = [
            .contextAssembly(sampleReportForRetryNote()),
            .text("черновик")
        ]
        parts = AssistantTurnPartsLogic.upsertRetryNote(parts, text: "⚠︎ Request failed: HTTP 503 — retry 2 of 10 in 2.0 s")
        #expect(kinds(parts) == ["contextAssembly", "text", "orchestratorNote"])
        parts = AssistantTurnPartsLogic.upsertRetryNote(parts, text: "⚠︎ Request failed: HTTP 503 — retry 3 of 10 in 4.0 s")
        #expect(kinds(parts) == ["contextAssembly", "text", "orchestratorNote"])
        guard case .orchestratorNote(let text) = parts[2] else {
            Issue.record("expected retry note at index 2")
            return
        }
        #expect(text.contains("retry 3 of 10"))
    }

    @Test("upsertRetryNote: чужие orchestratorNote не трогает")
    func upsertRetryNoteKeepsOtherNotes() {
        let parts = AssistantTurnPartsLogic.upsertRetryNote(
            [.orchestratorNote("план готов"), .text("x")],
            text: "⚠︎ Request failed: HTTP 503 — retry 2 of 10 in 2.0 s")
        #expect(kinds(parts) == ["orchestratorNote", "text", "orchestratorNote"])
        guard case .orchestratorNote(let first) = parts[0] else {
            Issue.record("expected plan note at index 0")
            return
        }
        #expect(first == "план готов")
    }

    @Test("preservingRetryNotes: заметка переживает перезапись таймлайна перед ответом")
    func preservingRetryNotes() {
        let note = "⚠︎ Request failed: HTTP 503 — retry 4 of 10 in 8.0 s"
        let existing: [MessagePartContent] = [
            .orchestratorNote(note),
            .text("старый")
        ]
        let replacement: [MessagePartContent] = [
            .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1"),
            .text("ответ")
        ]
        let merged = AssistantTurnPartsLogic.preservingRetryNotes(from: existing, into: replacement)
        #expect(kinds(merged) == ["tool:read_file", "orchestratorNote", "text"])
        guard case .orchestratorNote(let kept) = merged[1] else {
            Issue.record("expected retry note before answer")
            return
        }
        #expect(kept == note)

        // Дубль не плодится, если замена уже содержит заметку.
        let selfContained = AssistantTurnPartsLogic.preservingRetryNotes(
            from: existing,
            into: [.orchestratorNote(note), .text("итог")])
        #expect(kinds(selfContained) == ["orchestratorNote", "text"])
    }

    private func sampleReportForRetryNote() -> ContextAssemblyReport {
        ContextAssemblyReport(
            entries: [ContextAssemblyReport.Entry(
                id: "11111111-1111-1111-1111-111111111111",
                key: "request", title: "Запрос", request: "q",
                processing: "p", result: "r", status: .done,
                durationMilliseconds: 1)],
            summary: "s", durationMilliseconds: 1)
    }
}
