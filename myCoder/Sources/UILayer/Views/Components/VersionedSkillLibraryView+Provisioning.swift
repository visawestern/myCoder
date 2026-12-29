import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage

@MainActor
extension VersionedSkillLibraryView {
    /// - Input: the approved first opening of the clearly labelled local library.
    /// - Output: an actual reviewed-seed preparation result for this database generation.
    /// - What: asynchronous, coalesced local provisioning only; no request-time seed,
    ///   network, installation or ordinary chat mutation. Browsing remains a read-only path.
    /// - Dependencies: workspace-owned seed provisioner and prepared generation.
    func prepareReviewedLibrary(automaticPage: VersionedSkillSearchPage? = nil) {
        guard !provisionPending, let database, let provisioner else { return }
        revokeProvisionPresentation()
        guard let generation = database.startupReadReceipt else {
            provisionFailed = true
            return
        }
        provisionGeneration = generation
        provisionPending = true
        let revision = provisionRevision
        provisionTask = Task {
            do {
                let startingRevision = try await startingProvisionRevision(database, generation: generation,
                                                                           automaticPage: automaticPage)
                guard !Task.isCancelled, provisionRevision == revision else { return }
                guard let startingRevision,
                      automaticPage == nil || browser.page == automaticPage else {
                    provisionTask = nil
                    provisionPending = false
                    provisionFailed = automaticPage == nil
                    return
                }
                let report = try await provisioner.initializeReviewedLibrary(database: database, expectedGeneration: generation)
                let currentRevision = await Task.detached(priority: .utility) {
                    try? database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation) // best-effort: unavailable revision cannot refresh the view.
                }.value
                guard !Task.isCancelled, provisionRevision == revision else { return }
                provisionTask = nil
                provisionPending = false
                guard database.startupReadReceipt == generation, let currentRevision else {
                    provisionFailed = true
                    return
                }
                provisionReport = report
                if let shown = browser.page {
                    if shown.catalogRevision != currentRevision { browser.search() }
                } else if startingRevision != currentRevision, browser.pageStatus != .idle {
                    // An in-flight or failed old cursor may otherwise publish
                    // the previous revision after preparation has completed.
                    browser.search()
                }
            } catch {
                guard !Task.isCancelled, provisionRevision == revision else { return }
                provisionTask = nil
                provisionPending = false
                provisionFailed = true
            }
        }
    }

    /// - Input: the prepared generation and optional exact first, empty browse result.
    /// - Output: a revision to compare after preparation, or no automatic admission.
    /// - What: an empty *visible* page is not an empty database; check bounded existence off the main actor.
    /// - Dependencies: exact generation and prepared catalog metadata only.
    private func startingProvisionRevision(_ database: DatabaseManager, generation: DatabaseStartupReadReceipt,
                                           automaticPage: VersionedSkillSearchPage?) async throws -> Int64? {
        try await Task.detached(priority: .utility) { () throws -> Int64? in
            if let automaticPage {
                guard automaticPage.generation == generation,
                      try database.versionedSkillCatalogIsEmpty(expectedGeneration: generation,
                                                                 expectedRevision: automaticPage.catalogRevision)
                else { return nil }
                return automaticPage.catalogRevision
            }
            return try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation)
        }.value
    }

    /// - Input: the reference-library view is leaving or beginning a fresh local status.
    /// - Output: no late result can display in the old view.
    /// - What: cancels presentation only; a previously approved atomic seed may finish in its own actor.
    /// - Dependencies: local presentation revision and existing task.
    func revokeProvisionPresentation() {
        provisionTask?.cancel()
        provisionTask = nil
        provisionRevision = UUID()
        provisionGeneration = nil
        provisionReport = nil
        provisionPending = false
        provisionFailed = false
    }

    /// - Input: prepared generation and exact recorded provisioning report, if any.
    /// - Output: committed and expected guide/edition/batch/note counts, loading or explicit failure.
    /// - What: reports approved bundled preparation only, not installed or total catalog rows;
    ///   browsing remains available on partial completion or failure.
    /// - Dependencies: actual reviewed inventory preflight and import receipts.
    @ViewBuilder var provisioningStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: libraryLabels.reviewedSeed)
                .interfaceFont(size: 11)
                .foregroundColor(palette.textMuted)
            if provisionPending {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(verbatim: libraryLabels.preparing)
                }.interfaceFont(size: 11)
            } else if let report = provisionReport, database?.startupReadReceipt == provisionGeneration {
                Text(verbatim: report.isComplete ? libraryLabels.ready : libraryLabels.partial)
                    .interfaceFont(size: 11)
                Text(verbatim: libraryLabels.guides + ": " + count(report.guideCount, report.expectedGuideCount)
                     + " · " + libraryLabels.editions + ": " + count(report.editionCount, report.expectedEditionCount))
                    .interfaceFont(size: 11)
                Text(verbatim: libraryLabels.batches + ": " + count(report.completedBatchCount, report.expectedBatchCount)
                     + " · " + libraryLabels.inserted + ": " + String(report.insertedCount)
                     + " · " + libraryLabels.existing + ": " + String(report.alreadyPresentCount))
                    .interfaceFont(size: 11)
                noteProvisioningStatus(report)
                if report.isComplete && report.reusedOperation {
                    Text(verbatim: libraryLabels.reused).interfaceFont(size: 11)
                }
                if !report.isComplete {
                    if let failed = report.failedBatchID {
                        Text(verbatim: libraryLabels.failedBatch + ": " + failed).interfaceFont(size: 11)
                    }
                    Button(libraryLabels.retry) { prepareReviewedLibrary() }.controlSize(.small)
                }
            } else if provisionFailed || (provisionReport != nil && database?.startupReadReceipt != provisionGeneration) {
                unavailable(libraryLabels.failed)
                Button(libraryLabels.retry) { prepareReviewedLibrary() }.controlSize(.small)
            } else {
                Button(title(.locRefreshCatalog)) { prepareReviewedLibrary() }.controlSize(.small)
            }
        }
    }

    /// - Input: the same generation-bound reviewed library report.
    /// - Output: a separate note inventory and honest committed, pending or failed note state.
    /// - What: never adds note counts to logical guides/editions or claims notes were sent.
    /// - Dependencies: actual note and guide import receipts and localized library labels.
    @ViewBuilder private func noteProvisioningStatus(_ report: VersionedManualSkillProvisioningReport) -> some View {
        Text(verbatim: libraryLabels.referenceNotes + ": " + count(report.noteCount, report.expectedNoteCount))
            .interfaceFont(size: 11)
        Text(verbatim: libraryLabels.noteInserted + ": " + String(report.noteInsertedCount)
             + " · " + libraryLabels.noteExisting + ": " + String(report.noteAlreadyPresentCount))
            .interfaceFont(size: 11)
        if report.noteFailure != nil {
            unavailable(libraryLabels.notesFailed)
        } else if !report.isGuidesComplete && report.noteCount < report.expectedNoteCount {
            Text(verbatim: libraryLabels.notesPending).interfaceFont(size: 11)
        }
    }

    /// - Input: actual processed and expected inventory counts.
    /// - Output: a literal processed / expected indicator.
    /// - What: shows progress without inferring full catalog inventory.
    /// - Dependencies: integer counts in the actual provision report.
    private func count(_ processed: Int, _ expected: Int) -> String {
        String(processed) + " / " + String(expected)
    }
}
