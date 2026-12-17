import Foundation

import MyCoderCore
import MyCoderStorage
/// Запись доказательств работы по пунктам плана (книга, п. 1.5).
///
/// Вынесено из `ProjectWebToolExecutor.swift`, чтобы файл не превышал лимит
/// строк. Каждый релевантный вызов инструмента запоминается в общем реестре,
/// а чеклист принимает completed только при наличии такого вызова.
extension ProjectWebToolExecutor {

    /// - Input: канонический инструмент и нормализованный вызов.
    /// - Output: нет.
    /// - What: пишет вызов в `PlanEvidenceLedger` с ключом сессии (без id
    ///   сессии ключом служит корень проекта), отмечая скриншот браузера;
    ///   todo/task-инструменты работой не считаются.
    /// - Dependencies: `PlanEvidenceLedger`.
    package func recordPlanEvidence(tool: WebEmulatedTool, call: WebToolCall) {
        guard !PlanEvidenceLedger.nonEvidenceTools.contains(tool.rawValue) else { return }
        PlanEvidenceLedger.shared.record(
            sessionID: sessionId ?? "project:\(projectRoot)",
            tool: tool.rawValue,
            hasScreenshot: tool == .browserFetch && call.arguments["screenshot"] != nil)
    }
}
