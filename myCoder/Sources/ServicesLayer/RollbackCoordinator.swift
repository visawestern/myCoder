import Foundation

import MyCoderCore
import MyCoderStorage
/// Контекст запуска полного цикла отката: чистые данные планирования и
/// инъекции безопасности (снапшоты, корзина, пометка undo).
package struct RollbackCoordinatorContext {
    package let targetMessageID: String
    package let messages: [RollbackMessageRef]
    package let undoEntries: [RollbackUndoEntryRef]
    package let irreversibleActions: [IrreversibleAgentAction]
    package let snapshotRestoring: RollbackSnapshotRestoring
    package let trashStoring: RollbackTrashStoring
    package let undoMarking: RollbackUndoMarking

    package init(targetMessageID: String, messages: [RollbackMessageRef], undoEntries: [RollbackUndoEntryRef], irreversibleActions: [IrreversibleAgentAction], snapshotRestoring: RollbackSnapshotRestoring, trashStoring: RollbackTrashStoring, undoMarking: RollbackUndoMarking) {
        self.targetMessageID = targetMessageID
        self.messages = messages
        self.undoEntries = undoEntries
        self.irreversibleActions = irreversibleActions
        self.snapshotRestoring = snapshotRestoring
        self.trashStoring = trashStoring
        self.undoMarking = undoMarking
    }
}

/// Оркестратор полного цикла отката:
/// 1. детерминированный план (`RollbackPlanLogic`);
/// 2. если доступна внутренняя модель — аудитор диалога
///    (`RollbackPromptBuilder`), его вердикт дополняет отчёт, но НЕ
///    отменяет безопасный план; при недоступности — честный fallback;
/// 3. безопасное исполнение (`RollbackExecutor`): корзина → restore →
///    пометка undo;
/// 4. формирование данных оранжевого чипа отката.
package enum RollbackCoordinator {

    package typealias Auditor = (_ system: String, _ user: String) async throws -> String

    /// - Input: `context` — данные отката; `auditor` — опциональный аудитор.
    /// - Output: данные чипа для вставки в чат.
    /// - What: строит план, исполняет его и собирает отчёт и сводку.
    /// - Dependencies: `RollbackPlanLogic.makePlan`, `RollbackExecutor`, `RollbackChipData`.
    package static func run(context: RollbackCoordinatorContext,
                    auditor: Auditor? = nil) async -> RollbackChipData {
        let plan = RollbackPlanLogic.makePlan(
            targetMessageID: context.targetMessageID,
            messages: context.messages,
            undoEntries: context.undoEntries,
            irreversibleActions: context.irreversibleActions
        )

        let auditorStage: RollbackStage?
        // Аудитор — модель, то есть секунды ожидания. Когда откат полностью
        // обратим (нет необратимых действий), детерминированного плана
        // достаточно: иначе кнопка «Откатить» выглядит зависшей (owner report
        // 2026-12-03 — откат «тупит»).
        let needsAuditor = !context.irreversibleActions.isEmpty
        if let auditor, needsAuditor {
            auditorStage = await runAuditor(auditor, context: context)
        } else {
            auditorStage = RollbackStage(
                title: "Аудитор",
                success: true,
                detail: "Внутренняя модель не подключена — использован детерминированный план."
            )
        }

        let report = await RollbackExecutor.execute(
            plan: plan,
            restore: context.snapshotRestoring,
            trash: context.trashStoring,
            markUsed: context.undoMarking
        )

        var stages = report.stages
        if let auditorStage {
            stages.insert(auditorStage, at: 0)
        }

        let summary = makeSummary(plan: plan, diffsCount: report.diffs.count, error: report.error)
        let fullReport = RollbackReport(plan: plan, stages: stages, diffs: report.diffs, error: report.error)
        return RollbackChipData(createdAt: Date(), full: plan.full, summary: summary, report: fullReport)
    }

    /// - Input: `auditor`; `context`.
    /// - Output: стадия отката или nil.
    /// - What: строит system/user промпты и зовёт аудитора.
    /// - Dependencies: `RollbackPromptBuilder`, `Auditor`, `RollbackStage`.
    private static func runAuditor(_ auditor: Auditor,
                                   context: RollbackCoordinatorContext) async -> RollbackStage? {
        let system = RollbackPromptBuilder.systemPrompt()
        let user = RollbackPromptBuilder.userPrompt(
            targetMessageID: context.targetMessageID,
            messages: context.messages,
            irreversibleActions: context.irreversibleActions
        )
        do {
            let answer = try await auditor(system, user)
            guard let verdict = RollbackPromptBuilder.parseVerdict(answer) else {
                return RollbackStage(title: "Аудитор", success: false,
                                     detail: "Ответ аудитора не распознан — использован план.")
            }
            let detail = verdict.canRollback
                ? "Аудитор подтвердил: откат возможен."
                : "Аудитор предупредил о необратимом: \(verdict.irreversible.joined(separator: ", "))."
            return RollbackStage(title: "Аудитор", success: verdict.canRollback, detail: detail)
        } catch {
            return RollbackStage(title: "Аудитор", success: false,
                                 detail: "Аудитор недоступен (\(error.localizedDescription)) — использован план.")
        }
    }

    /// - Input: план, число диффов, ошибка или nil.
    /// - Output: короткая сводка отката.
    /// - What: при ошибке возвращает её текст, иначе описывает полноту и число файлов.
    /// - Dependencies: `RollbackPlan`.
    private static func makeSummary(plan: RollbackPlan, diffsCount: Int, error: String?) -> String {
        if let error {
            return "Ошибка: \(error)"
        }
        let outcome = plan.full ? "полный" : "частичный"
        let files = diffsCount == 1 ? "1 файл" : "\(diffsCount) файла(ов)"
        if plan.full {
            return "Откат \(outcome): восстановлено \(files)."
        }
        return "Откат \(outcome) до \(plan.visibilityCutMessageID ?? "границы") — \(plan.stopReason ?? "")"
    }
}
