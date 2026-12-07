import Foundation
import Testing
@testable import myCoder

/// Аудит стадий сборки точечного контекста (owner 2026-12-08): лог стадии
/// обязан честно показывать, что реально попало в пакет, а не «всё плохо»
/// при полных инструкциях проекта или «done» при пустом содержании.
@Suite("Стадии контекста: честный лог выбора")
struct StageSelectionAuditTests {

    @Test("skillsResult видит инструкции проекта, даже когда скиллов нет")
    func skillsResultSeesProjectInstructions() {
        let (text, status) = ContextAssemblyLogLogic.skillsResult(sections: [
            ContextSection(title: "Инструкции проекта (AGENTS.md)", body: "правила проекта"),
        ])
        #expect(status == .done)
        #expect(text.contains("AGENTS.md"))
    }

    @Test("skillsResult: ни скиллов, ни инструкций — по-прежнему warning")
    func skillsResultStillWarnsWhenEmpty() {
        let (text, status) = ContextAssemblyLogLogic.skillsResult(sections: [
            ContextSection(title: "Запрос", body: "q")
        ])
        #expect(status == .warning)
        #expect(text.contains("нет"))
    }

    @Test("Ledger со пустым содержанием закрывается warning, а не done")
    func emptyLedgerIsWarning() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+DirectSendContext.swift")
        #expect(source.contains("status: (taskLedger?.summaryText.isEmpty ?? true) ? .warning : .done"))
    }

    @Test("Строка запроса стадии обрезана: гигантский ход не дампится в лог")
    func requestStageCapsLongMessage() {
        let log = ContextAssemblyLogLogic.begin(
            message: String(repeating: "x", count: 5_000), projectRoot: "/tmp/p")
        let entry = log.entries.first
        #expect((entry?.request.count ?? 0) <= 640)
        #expect(entry?.request.contains("символов") == true)
    }

    @Test("Сборка майнит память из ленты перед компиляцией")
    func sendPathMinesMemory() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+DirectSendContext.swift")
        #expect(source.contains("mineAndPersist("))
        #expect(source.contains("sourceMessages: sourceMessages"))
        #expect(source.contains("новых из переписки"))
    }
}
