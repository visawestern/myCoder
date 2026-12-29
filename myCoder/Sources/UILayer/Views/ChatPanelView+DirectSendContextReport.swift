import SwiftUI
import MyCoderServices

extension ChatPanelView {
    /// - Input: actual compiled context facts and exact destination session.
    /// - Output: finalized context-assembly presentation report, if any.
    /// - What: close each context journal stage with its observed evidence before delivering the assistant.
    /// - Dependencies: ContextAssemblyLogLogic, appState context compilation.
    @MainActor
    func finishDirectContextAssembly(preparation: SendContextPreparation, projectRoot: String,
        contextEnabled: Bool, impact: ImpactReport?, impactTimedOut: Bool,
        systemPromptBytes: Int, historyTurnCount: Int, sessionID: String?) -> ContextAssemblyReport? {
        appState.setContextStage(
            ContextStageLogLogic.doneLine(
                fileCount: preparation.pack?.manifest.included.count ?? 0,
                memoryCount: preparation.pack?.memoryIDs.count ?? 0,
                hasGraph: preparation.pack?.sections.contains { $0.title == ContextSection.codeGraphTitle } ?? false,
                hasImpact: preparation.pack?.sections.contains { $0.title == ContextSection.impactTitle } ?? false
            ),
            sessionID: sessionID
        )
        // Close the journal: every action now has its real outcome, and
        // the skipped ones say why they were skipped.
        let finalizedLog = appState.completeContextAssembly(ContextAssemblyLogLogic.Facts(
            preparation: preparation,
            projectRoot: projectRoot,
            contextEnabled: contextEnabled,
            plannerEnabled: appState.isLocalQueryPlannerEnabled,
            impact: impact,
            impactTimedOut: impactTimedOut,
            systemPromptBytes: systemPromptBytes,
            historyTurnCount: historyTurnCount
        ), sessionID: sessionID)
        appState.endContextCompilation(sessionID: sessionID)
        return finalizedLog.hasEntries
            ? ContextAssemblyLogLogic.report(from: finalizedLog)
            : nil
    }
}
