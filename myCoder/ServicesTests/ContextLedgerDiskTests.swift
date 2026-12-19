import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга, п. 1.6: автоматически добавляемый контекст после удаления и
/// переименования файлов (в том числе в заново открытом чате) не называет
/// старые пути — ни через сводку задачи, ни через строку плана запроса.
@Suite("Сводка задачи и план запроса сверяются с диском (1.6)")
struct ContextLedgerDiskTests {
    @Test("Удалённый и переименованный файлы пропадают из пакета, живой остаётся")
    func staleLedgerAndPlanPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Keep.swift", "Old.swift", "Gone.swift"] {
            try "struct \(name.dropLast(6)) {}".write(
                to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        _ = PointContextIndexLogic.records(projectPath: root.path)
        let ledger = TaskLedger(
            sessionID: "s", projectPath: root.path, goal: "Почистить модели",
            constraints: [], decisions: [], entities: [],
            artifacts: ["Keep.swift", "Old.swift", "Gone.swift"], openQuestions: [],
            coverage: ["m1"], sourceMessageIDs: ["m1"], updatedAt: 0)
        let plan = LocalQueryPlanResult(
            plan: LocalQueryPlan(intent: .fix, terms: ["модели"], symbols: [],
                                 files: ["Keep.swift", "Old.swift"], memoryTags: []),
            status: .local(model: "internal-test"), dropped: [])
        // Мимо чата: один файл удалён, другой переименован. Затем чат
        // открывается заново — индекс и доска читаются с диска.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gone.swift"))
        try FileManager.default.moveItem(at: root.appendingPathComponent("Old.swift"),
                                         to: root.appendingPathComponent("New.swift"))
        let records = PointContextIndexLogic.records(projectPath: root.path)
        let board = ContextBoardBuilder.build(projectPath: root.path, records: records)
        let pack = TurnContextCompiler.compile(
            message: "продолжай", board: board, projectRoot: root.path,
            ledger: ledger, localPlan: plan, records: records)
        #expect(!pack.text.contains("Old.swift"))
        #expect(!pack.text.contains("Gone.swift"))
        #expect(pack.text.contains("Keep.swift"))
        #expect(pack.text.contains("Файлов из истории задачи сейчас нет на диске: 2"))
        #expect(pack.ledgerSummary?.contains("Old.swift") == false)
        // Сохранённая сводка не переписывается: фильтр действует на один ход.
        #expect(ledger.artifacts == ["Keep.swift", "Old.swift", "Gone.swift"])
    }

    @Test("Без пропавших файлов сводка и строка плана не меняются")
    func unchangedWhenAllExist() {
        let ledger = TaskLedger(
            sessionID: "s", projectPath: "/p", goal: "g", constraints: [], decisions: [], entities: [],
            artifacts: ["A.swift"], openQuestions: [], coverage: [], sourceMessageIDs: [], updatedAt: 0)
        #expect(TurnContextCompiler.liveLedgerSummary(ledger) { _ in true } == ledger.summaryText)
        let plan = LocalQueryPlanResult(
            plan: LocalQueryPlan(intent: .fix, terms: [], symbols: [], files: ["A.swift"], memoryTags: []),
            status: .local(model: "m"), dropped: [])
        #expect(TurnContextCompiler.livePlanTraceText(plan) { _ in true }
            == TurnContextCompiler.planTraceText(plan))
        #expect(!TurnContextCompiler.livePlanTraceText(plan) { _ in false }.contains("A.swift"))
    }
}
