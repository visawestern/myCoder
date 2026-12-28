import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@Suite("Point context delivery language")
struct ContextPromptLanguageTests {
    @Test("Selection, ordering and the audit use the language captured at submission")
    func englishRoundTrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) } }
        let file = folder.appendingPathComponent("Example.txt")
        try "Sample app".write(to: file, atomically: true, encoding: .utf8)
        let ledger = TaskLedger(sessionID: "s", projectPath: folder.path, goal: "Labels", constraints: ["Keyboard"],
            decisions: ["Next"], entities: ["A"], artifacts: [], openQuestions: ["Check?"], coverage: [],
            sourceMessageIDs: [], updatedAt: 10)
        let prepared = await SendContextPreparationLogic.prepareAsync(
            message: "Check button labels", records: [], projectPath: folder.path, isEnabled: true,
            ledger: ledger, localPlan: .init(status: .fallback(reason: "no JSON object"), dropped: []),
            systemPrompt: "Check sample", hasTaskInstructions: true,
            attachedFiles: [FileInfo(name: "Example.txt", type: .unknown, path: file.path)], language: .english)
        let ordered = await PointMaterialPreparation.prepare(prepared, previous: []).preparation
        let pack = try #require(ordered.pack)
        #expect(pack.language == .english)
        #expect(pack.text == ordered.modelText)
        #expect(pack.auditText.range(of: "[А-ЯЁа-яё]", options: .regularExpression) == nil)
        for label in ["System instruction", "Task state", "Request plan", "Attached files", "Gaps", "Request"] {
            #expect(pack.auditText.contains("## " + label + "\n"))
        }
        #expect(pack.text.contains("Sample app"))
        #expect(pack.text.contains("Deterministic plan (local planner: no JSON object)"))
        let groups = TurnPresentation.inspectionTabs(pack.auditText)
        #expect(groups.first?.body == pack.auditText)
        #expect(groups.first { $0.title == "Инструкции" }?.body.contains("Check sample") == true)
        #expect(groups.first { $0.title == "Запрос" }?.body.hasSuffix("Check button labels") == true)
        let full = ordered.modelText + "\n\n## Local reference\nSynthetic note"
        let parts = SendContextPreparationLogic.contextParts(ordered, enrichedText: full)
        #expect(MessageContextSheetLogic.compiledContext(in: parts) == "## System instruction\nCheck sample\n\n" + full)
    }

    @Test("Preserve user text and parse criteria in both prompt layouts")
    func literalInputs() {
        let marker = "## Системная инструкция\nПользовательский заголовок"
        let sections = [ContextSection(title: "Запрос", body: marker),
                        ContextSection(title: TurnContextCompiler.acceptanceSectionTitle, body: "- 2 + 2 = 4")]
        for language in [AppLanguage.english, .russian] {
            let wire = TurnContextCompiler.render(sections: sections, unknowns: [], dropped: [], language: language)
            #expect(wire.hasSuffix(marker))
            #expect(wire.contains(language == .russian ? "## Запрос\n" : "## Request\n"))
            #expect(TurnContextCompiler.acceptanceCriteria(inAudit: wire) == ["2 + 2 = 4"])
        }
    }

    @Test("Standalone conversation labels are English")
    func history() throws {
        let history: [ChatHistoryBuilder.Turn] = [.init(role: "user", content: "Which button?", isFinished: true),
            .init(role: "assistant", content: "The button on the left.", isFinished: true)]
        let result = try #require(TurnContextCompiler.compileChatHistory(
            message: "Check labels", turns: history, systemPrompt: "Sample", language: .english))
        #expect(result.auditText.range(of: "[А-ЯЁа-яё]", options: .regularExpression) == nil)
        #expect(result.text.contains("## Chat history\n"))
        #expect(result.text.contains("The button on the left."))
    }
}
