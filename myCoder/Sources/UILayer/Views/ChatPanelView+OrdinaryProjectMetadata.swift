import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension OrdinaryTaskGuidanceHostInput {
    /// - Input: actual completed ordinary preparation and its final system receipt, live mounted panel and phase.
    /// - Output: existing context assembly report plus optional inert local metadata rows.
    /// - What: off-actor bounded metadata search and final current route/phase/owner proof; do not alter
    ///   request messages, active profile, tool contract or dispatch admission.
    /// - Dependencies: OrdinaryProjectMetadataShortlist and the actual H05 presentation.
    func finishReportWithOwnedMetadata(final: TaskGuidanceFinalComposition.Prepared,
        complete: PreparedOrdinaryDirectHistory, panel: ChatPanelView, primary: RotationTarget,
        phases: TurnPhaseCenter) async -> ContextAssemblyReport? {
        guard var report = finishReport(final.instruction, final.guidance) else { return nil }
        guard final.bound.pending.scope.owner.projectRoot != nil,
              metadataScope(panel: panel, primary: primary, complete: complete, phases: phases) != nil else {
            return report
        }
        let database = panel.appState.databaseBridge.db
        let raw = prompt, bound = final.bound, proof = complete.authoredProof
        let work = Task.detached(priority: .utility) { () -> OrdinaryProjectMetadataShortlist.Prepared? in
            do { return try OrdinaryProjectMetadataShortlist.prepare(bound: bound, proof: proof,
                rawPrompt: raw, database: database) }
            catch { return nil } // Optional local metadata may not affect the normal request.
        }
        let staged = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard let staged else { return report }
        do {
            guard let rows = try OrdinaryProjectMetadataShortlist.metadataForPublication(staged,
                proof: proof, rawPrompt: raw, database: database, turn: complete.binding.turn, phases: phases,
                current: { metadataScope(panel: panel, primary: primary, complete: complete, phases: phases) }),
                !rows.isEmpty else { return report }
            report.entries.append(OrdinaryMetadataReportCopy.entry(rows, language: panel.appState.appLanguage))
        } catch { return report }
        return report
    }

    /// - Input: original actual host, bound ordinary presentation, physical route and phase.
    /// - Output: same live mounted exact scope only, or nil after owner/route/phase changes.
    /// - What: optional metadata must not change existing dispatch admission.
    /// - Dependencies: existing currentScope and admitDispatch.
    private func metadataScope(panel: ChatPanelView, primary: RotationTarget,
        complete: PreparedOrdinaryDirectHistory, phases: TurnPhaseCenter) -> TaskGuidanceOwnerReceipt.Scope? {
        guard !Task.isCancelled, let current = currentScope(panel: panel, primary: primary),
              complete.taskGuidance?.bound.pending.scope == current else { return nil }
        do {
            try complete.admitDispatch(store: panel.messageStore, phases: phases)
            return current
        } catch { return nil }
    }
}

enum OrdinaryMetadataReportCopy {
    /// - Input: exact inert edition metadata and selected display language.
    /// - Output: local context assembly entry with provenance, matched terms and not-sent label.
    /// - What: render metadata only, never imported body, provider prompt or command.
    /// - Dependencies: immutable Suggestion and ContextAssemblyReport.
    static func entry(_ rows: [TaskGuidanceMetadataShortlist.Suggestion], language: AppLanguage) -> ContextAssemblyReport.Entry {
        let (title, notSent) = OrdinaryMetadataReportLabels.localized(language)
        let stack = rows.first?.exactDeclaredStack ?? ""
        let result = rows.map { row in
            let edition = row.edition
            return "\(edition.guideID)@\(edition.versionLabel) · \(edition.sourceOrigin)/\(edition.sourceLocator) · \(edition.sourceRevision)\n"
                + "SHA-256 · " + edition.bodySHA256 + "\n"
                + row.matchedTopics.map(\.token).joined(separator: ", ")
        }.joined(separator: "\n")
        return .init(key: "ordinary-local-guide-metadata", title: title, request: stack,
            processing: notSent, result: result, status: .done, durationMilliseconds: nil)
    }

}
