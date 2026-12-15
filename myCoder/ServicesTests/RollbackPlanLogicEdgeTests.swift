import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `RollbackPlanLogic`: blocked-шаги без снапшота/уже
/// откаченные, undo-записи с исчезнувшим сообщением, необратимые действия с
/// неизвестным сообщением и частичный откат. Чистая логика.
@Suite("Планирование отката — граничные ветви")
struct RollbackPlanLogicEdgeTests {

    private func msg(_ id: String, role: String = "user", content: String = "q",
                     createdAt: Double = 100) -> RollbackMessageRef {
        RollbackMessageRef(id: id, createdAt: createdAt, role: role, content: content)
    }

    @Test("Целевой запрос не найден — честный отказ")
    func targetNotFound() {
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "missing",
            messages: [msg("m1")],
            undoEntries: [], irreversibleActions: [])
        #expect(!plan.full)
        #expect(plan.stopReason?.contains("не найден") == true)
    }

    @Test("Undo-шаг без снапшота → blocked с причиной")
    func blockedNoSnapshot() {
        let entry = RollbackUndoEntryRef(id: "u1", path: "a.swift", snapshotID: nil,
                                         actionType: "write", canUndo: true,
                                         createdAt: 101, messageID: "m2")
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: [msg("m1"), msg("m2", role: "assistant", createdAt: 101)],
            undoEntries: [entry], irreversibleActions: [])
        #expect(plan.steps.count == 1)
        #expect(plan.steps[0].status == .blocked)
        #expect(plan.steps[0].reason?.contains("Снапшот") == true)
    }

    @Test("Уже откаченный undo-шаг → blocked с другой причиной")
    func blockedAlreadyUndone() {
        let entry = RollbackUndoEntryRef(id: "u1", path: "a.swift", snapshotID: "snap",
                                        actionType: "write", canUndo: false,
                                        createdAt: 101, messageID: "m2")
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: [msg("m1"), msg("m2", role: "assistant", createdAt: 101)],
            undoEntries: [entry], irreversibleActions: [])
        #expect(plan.steps[0].status == .blocked)
        #expect(plan.steps[0].reason?.contains("откачено") == true)
    }

    @Test("Undo-запись с исчезнувшим сообщением — запасной путь по времени")
    func undoEntryMissingMessageFallback() {
        let entry = RollbackUndoEntryRef(id: "u1", path: "a.swift", snapshotID: "snap",
                                        actionType: "write", canUndo: true,
                                        createdAt: 101, messageID: "gone")
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: [msg("m1"), msg("m2", role: "assistant", createdAt: 101)],
            undoEntries: [entry], irreversibleActions: [])
        #expect(plan.steps.count == 1)
        #expect(plan.steps[0].status == .done)
    }

    @Test("Необратимое действие с неизвестным сообщением —игнорируется, откат полный")
    func irreversibleUnknownMessageIgnored() {
        let action = IrreversibleAgentAction(messageID: "gone", toolName: "run_command")
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: [msg("m1"), msg("m2", role: "assistant", createdAt: 101)],
            undoEntries: [], irreversibleActions: [action])
        #expect(plan.full)
        #expect(plan.stopReason == nil)
    }

    @Test("Несколько барьеров сортируются и дают частичный откат")
    func multipleBarriersPartialRollback() {
        let messages = [
            msg("m1"),
            msg("m2", role: "assistant", createdAt: 101),
            msg("m3", role: "assistant", createdAt: 102),
            msg("m4", role: "assistant", createdAt: 103)
        ]
        let actions = [
            IrreversibleAgentAction(messageID: "m4", toolName: "run_command"),
            IrreversibleAgentAction(messageID: "m2", toolName: "git_push")
        ]
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: messages, undoEntries: [], irreversibleActions: actions)
        #expect(!plan.full)
        #expect(plan.visibilityCutMessageID != nil)
    }

    @Test("Полный откат последнего запроса возвращает promtRestore")
    func fullRollbackRestoresPrompt() {
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: "m1",
            messages: [msg("m1", content: "my prompt")],
            undoEntries: [], irreversibleActions: [])
        #expect(plan.full)
        #expect(plan.promptRestore == "my prompt")
    }
}
