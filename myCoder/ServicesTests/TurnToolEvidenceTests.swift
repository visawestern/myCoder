import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Токен-экономия (owner 2026-12-08): гейт качества и верификация цели
/// раньше получали только прозу ответа (`content`), а вызовы инструментов
/// лежат в `parts`. Ревьюер писал «инструмент не вызван» при выполненной
/// работе → авто-продолжение заставляло модель повторять уже сделанное.
@Suite("Turn tool evidence — гейты видят выполненные инструменты")
struct TurnToolEvidenceTests {

    private func parts() -> [MessagePartContent] {
        [
            .reasoning("plan plan plan"),
            .text("Сделал виртуальный файл и проверил фон."),
            .toolCall(name: "write_file", args: "path=plan://detailed.md content=PLANWS-LIVE-OK",
                      result: "ok: wrote plan://detailed.md (14 chars, memory only)", callID: "1"),
            .toolCall(name: "run_command", args: "command=echo BG-LIVE-42 background=true",
                      result: "background task started id=ABC", callID: "2"),
            .toolCall(name: "wait_background", args: "id=ABC",
                      result: "BG-LIVE-42\n(exit 0)", callID: "3"),
            .toolCall(name: "read_file", args: "path=missing.md",
                      result: "error: cannot read missing.md", callID: "4"),
            .toolCall(name: "grep", args: "pattern=x", result: nil, callID: "5"),
        ]
    }

    @Test("evidence содержит прозу и все инструменты со статусами")
    func evidenceIncludesToolsWithStatuses() {
        let text = TurnToolEvidence.evidenceText(parts: parts(), fallbackContent: "fallback")
        #expect(text.contains("Сделал виртуальный файл"))
        #expect(text.contains("write_file"))
        #expect(text.contains("plan://detailed.md"))
        #expect(text.contains("wait_background"))
        #expect(text.contains("BG-LIVE-42"))
        #expect(text.contains("FAILED"))
        #expect(text.contains("error: cannot read missing.md"))
    }

    @Test("рассуждения не попадают в evidence (экономия токенов)")
    func reasoningExcluded() {
        let text = TurnToolEvidence.evidenceText(parts: parts(), fallbackContent: "fallback")
        #expect(!text.contains("plan plan plan"))
    }

    @Test("без tool-вызовов evidence равен fallback-прозе")
    func fallbackWhenNoTools() {
        let text = TurnToolEvidence.evidenceText(
            parts: [.text("просто текст")], fallbackContent: "полный ответ")
        #expect(text == "полный ответ")
    }

    @Test("успешные вызовы попадают в alreadyDone-итог для feedback")
    func successfulSummary() {
        let summary = TurnToolEvidence.successfulCallsSummary(parts: parts())
        #expect(summary.contains("write_file"))
        #expect(summary.contains("wait_background"))
        #expect(!summary.contains("read_file")) // FAILED не предлагаем как готовое
    }

    @Test("сводка называет путь файла и команду, дубли схлопнуты")
    func successfulSummaryShowsArgs() {
        let jsonParts: [MessagePartContent] = [
            .toolCall(name: "write_file",
                      args: "{\"path\":\"aquarium.html\",\"content\":\"x\"}",
                      result: "ok", callID: "1"),
            .toolCall(name: "write_file",
                      args: "{\"path\":\"aquarium.html\",\"content\":\"x\"}",
                      result: "ok", callID: "2"),
            .toolCall(name: "run_command",
                      args: "{\"command\":\"swift test --filter X\"}",
                      result: "ok", callID: "3"),
        ]
        let summary = TurnToolEvidence.successfulCallsSummary(parts: jsonParts)
        #expect(summary.contains("write_file path=aquarium.html -> OK"))
        #expect(summary.contains("run_command command=swift test"))
        // Дубли (тот же тул + тот же путь) схлопнуты в одну строку.
        #expect(summary.components(separatedBy: "write_file").count == 2)
    }

    @Test("промпт ревьюера содержит раздел инструментов и запрет ложных обвинений")
    func verdictPromptHasEvidenceSection() {
        let messages = AnswerQualityGate.verdictPrompt(
            request: "запиши план и проверь фон",
            answer: "готово",
            planText: "",
            toolEvidence: "- write_file -> OK")
        let joined = messages.map(\.content).joined(separator: "\n")
        #expect(joined.contains("ИСПОЛНЕННЫЕ ИНСТРУМЕНТЫ"))
        #expect(joined.contains("write_file"))
        #expect(joined.contains("не вызван") || joined.contains("не утверждай") || joined.contains("Не утверждай"))
    }

    @Test("feedback продолжения перечисляет уже выполненное и запрещает повторы")
    func continueFeedbackListsAlreadyDone() {
        let verdict = QualityGateVerdict(
            score: 40, findings: [], missing: ["write_file не вызван"],
            requiresUser: false, reason: "ревьюер ошибся")
        let feedback = AnswerQualityGate.continueFeedback(
            verdict: verdict, alreadyDone: "- write_file -> OK")
        #expect(feedback.contains("УЖЕ ВЫПОЛНЕНО"))
        #expect(feedback.contains("write_file"))
        #expect(feedback.contains("не повторяй"))
    }

    @Test("evidence ограничено по длине")
    func evidenceIsBounded() {
        let huge = String(repeating: "x", count: 100_000)
        let text = TurnToolEvidence.evidenceText(
            parts: [.toolCall(name: "read_file", args: "path=a", result: huge, callID: "1")],
            fallbackContent: "fb")
        #expect(text.count <= TurnToolEvidence.maxEvidenceCharacters + 2000)
    }
}
