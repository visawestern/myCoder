import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Offscreen observation for the actual index browser's visible metadata and
/// literal body. No alternate read source or action path.
@MainActor
struct SkillCatalogIndexFixture {
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette
    let presented: @MainActor (Int64, Bool, CGSize) -> Void
    let previewControl: @MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void

    init(language: AppLanguage, palette: SkillCatalogReferencePalette,
         presented: @escaping @MainActor (Int64, Bool, CGSize) -> Void,
         previewControl: @escaping @MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.language = language
        self.palette = palette
        self.presented = presented
        self.previewControl = previewControl
    }
}

/// Read-only indexed local database. The existing installed-skill branch
/// stays operationally separate; this view never mounts it or opens files.
@MainActor
package struct VersionedSkillLibraryView: View {
    @State private var browser: SkillCatalogIndexBrowser
    @State private var provisionTask: Task<Void, Never>?
    @State private var provisionRevision = UUID()
    @State private var provisionGeneration: DatabaseStartupReadReceipt?
    @State private var provisionReport: VersionedManualSkillProvisioningReport?
    @State private var provisionPending = false
    @State private var provisionFailed = false
    private let database: DatabaseManager?
    private let provisioner: VersionedManualSkillSeedProvisioner?
    private let fixture: SkillCatalogIndexFixture?

    package init(database: DatabaseManager, provisioner: VersionedManualSkillSeedProvisioner) {
        _browser = State(initialValue: SkillCatalogIndexBrowser(database: database))
        self.database = database
        self.provisioner = provisioner
        fixture = nil
    }

    init(browser: SkillCatalogIndexBrowser, fixture: SkillCatalogIndexFixture) {
        _browser = State(initialValue: browser)
        database = nil // synthetic mounted reference only, never seed provisioning
        provisioner = nil
        self.fixture = fixture
    }

    private var language: AppLanguage { fixture?.language ?? LocalizationRuntime.currentLanguage }
    private var palette: SkillCatalogReferencePalette { fixture?.palette ?? .current }
    private var labels: SkillCatalogIndexLabels { .localized(language) }
    private var libraryLabels: VersionedSkillLibraryLabels { .localized(language) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title(.locSkillCatalogReferenceDescription))
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if database != nil { provisioningStatus }
            browseControls
            if browser.pageStatus == .loading {
                ProgressView().controlSize(.small)
            } else if let page = browser.page {
                pageContent(page, revision: browser.pageRevision)
            } else if browser.pageStatus != .idle {
                unavailable(title(.locSkillCatalogReferenceUnavailable))
            }
        }
        .onAppear {
            browser.search()
            if database != nil { prepareReviewedLibrary() }
        }
        .onDisappear {
            browser.close()
            revokeProvisionPresentation()
        }
    }

    /// - Input: the approved first opening of the clearly labelled local library.
    /// - Output: an actual reviewed-seed preparation result for this database generation.
    /// - What: asynchronous, coalesced local provisioning only; no request-time seed,
    ///   network, installation or ordinary chat mutation. Browsing remains a read-only path.
    /// - Dependencies: workspace-owned seed provisioner and prepared generation.
    private func prepareReviewedLibrary() {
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
                let report = try await provisioner.initializeReviewedLibrary(database: database, expectedGeneration: generation)
                guard !Task.isCancelled, provisionRevision == revision else { return }
                provisionTask = nil
                provisionPending = false
                guard database.startupReadReceipt == generation else {
                    provisionFailed = true
                    return
                }
                provisionReport = report
                browser.search() // one fresh, bounded metadata cursor after actual import
            } catch {
                guard !Task.isCancelled, provisionRevision == revision else { return }
                provisionTask = nil
                provisionPending = false
                provisionFailed = true
            }
        }
    }

    /// - Input: the reference-library view is leaving or beginning a fresh local status.
    /// - Output: no late result can display in the old view.
    /// - What: cancels presentation only; a previously approved atomic seed may finish in its own actor.
    /// - Dependencies: local presentation revision and existing task.
    private func revokeProvisionPresentation() {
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
    @ViewBuilder private var provisioningStatus: some View {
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

    /// - Input: manually typed search and exact metadata selectors.
    /// - Output: a single submitted query, not updates to operational skill settings.
    /// - What: editing invalidates prior controls; Search/Return explicitly retrieves metadata.
    /// - Dependencies: SkillCatalogSearchDraft.
    private var browseControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            field(title(.locSearchSkills), \.text)
            Picker(selection: Binding(get: { browser.draft.evidence }, set: { browser.selectEvidence($0) })) {
                Text(verbatim: PointCopy.anyCheck.localized(language)).tag(VersionedSkillSearchQuery.Evidence.any)
                Text(verbatim: PointCopy.checkPassed.localized(language)).tag(VersionedSkillSearchQuery.Evidence.passed)
                Text(verbatim: PointCopy.checkFailed.localized(language)).tag(VersionedSkillSearchQuery.Evidence.failed)
                Text(verbatim: PointCopy.inconclusiveCheck.localized(language)).tag(VersionedSkillSearchQuery.Evidence.inconclusive)
                Text(verbatim: PointCopy.noCheck.localized(language)).tag(VersionedSkillSearchQuery.Evidence.missing)
            } label: { Text(verbatim: PointCopy.latestCheck.localized(language)) }
            .controlSize(.small)
            field(title(.locSkillCatalogCategory), \.category)
            field(title(.locPickerTag), \.tag)
            field(SkillCatalogManualReferenceLabels.localized(language).stack, \.stack)
            HStack {
                field(libraryLabels.currentVersion, \.version)
                Button(title(.locSearch)) { browser.search() }.controlSize(.small)
            }
        }
    }

    /// - Input: filter label and writable draft field key.
    /// - Output: one bound local filter text field.
    /// - What: routes edits through the browser's stale-receipt revocation.
    /// - Dependencies: browser draft and edit(_:to:).
    private func field(_ label: String, _ key: WritableKeyPath<SkillCatalogSearchDraft, String>) -> some View {
        TextField(label, text: Binding(
            get: { browser.draft[keyPath: key] }, set: { browser.edit(key, to: $0) }
        ))
        .zcodeTextFieldStyle()
        .onSubmit { browser.search() }
    }

    /// - Input: one loaded metadata-only current-head page and its read revision.
    /// - Output: lazy cards and explicit previous/next controls.
    /// - What: displays only actual result count, not a guessed full match count.
    /// - Dependencies: opaque Storage cursor.
    private func pageContent(_ page: VersionedSkillSearchPage, revision: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: labels.displayed + String(page.hits.count))
                .interfaceFont(size: 12)
                .foregroundColor(palette.textMuted)
            if page.hits.isEmpty {
                Text(verbatim: title(.locSkillCatalogNoMatches))
                    .interfaceFont(size: 12)
                    .foregroundColor(palette.textSecondary)
            } else {
                pageControls(previous: browser.hasPreviousPage, next: page.nextCursor != nil) { forward in
                    browser.navigatePage(forward: forward, presented: revision)
                }
                if page.hasMore && page.nextCursor == nil { unavailable(labels.refine) }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(page.hits, id: \.editionID) { hit in
                        metadataCard(hit, history: false, revision: revision)
                        if browser.previewIDs == [hit.editionID] && !browser.previewInHistory { previewContent }
                        if browser.historyGuideID?.utf8.elementsEqual(hit.guideID.utf8) == true {
                            historyContent
                        }
                    }
                }
            }
        }
    }

    /// - Input: one exact current result row and the actual list's revision.
    /// - Output: compact reference card with explicit disclosure.
    /// - What: actions resolve that ID from the presented list again, never arbitrary paths.
    /// - Dependencies: metadata-only index and immutable edition digest.
    private func metadataCard(_ hit: VersionedSkillSearchHit, history: Bool, revision: UUID) -> some View {
        observed(VStack(alignment: .leading, spacing: 7) {
            IndexedSkillMetadataContent(hit: hit, language: language, palette: palette)
            HStack {
                previewButton(hit, history: history, revision: revision)
                if !history {
                    Button(labels.editions) { browser.toggleHistory(hit.editionID, presented: revision) }
                } else if browser.history != nil {
                    Button {
                        browser.toggleComparison(hit.editionID, presented: revision)
                    } label: {
                        Label(labels.compareSelect,
                              systemImage: browser.comparisonIDs.contains(hit.editionID) ? "checkmark.square" : "square")
                    }
                    .disabled(hit.bodySHA256 == nil
                        || (browser.comparisonIDs.count == 2 && !browser.comparisonIDs.contains(hit.editionID)))
                }
            }.controlSize(.small)
            if hit.bodySHA256 == nil {
                Text(verbatim: labels.bodyUnavailable).foregroundColor(palette.textMuted)
                    .interfaceFont(size: 11)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 3)), edition: hit.editionID, body: false)
        .id(IndexedSkillDisplayIdentity(edition: hit.editionID, revision: revision))
    }

    /// - Input: one actual preview control and its rendered list revision.
    /// - Output: the same Button action in production or offscreen observation.
    /// - What: a preview never evaluates the guide text.
    /// - Dependencies: browser's exact edition admission.
    @ViewBuilder private func previewButton(_ hit: VersionedSkillSearchHit, history: Bool, revision: UUID) -> some View {
        let button = Button(browser.previewIDs == [hit.editionID] && browser.previewInHistory == history
                            ? title(.locPanelCollapseSection) : labels.preview) {
            browser.togglePreview(hit.editionID, inHistory: history, presented: revision)
        }
        .help(labels.preview)
        .disabled(hit.bodySHA256 == nil)
        if let fixture {
            button.buttonStyle(IndexedSkillPreviewCaptureStyle(edition: hit.editionID, revision: revision,
                history: history, capture: fixture.previewControl))
        } else {
            button
        }
    }

    /// - Input: explicitly disclosed stored-version metadata page.
    /// - Output: its compact cards and explicit comparison, never all version bodies.
    /// - What: stale history controls cannot refer to another guide or cached page.
    /// - Dependencies: current history read revision and its cursor.
    @ViewBuilder private var historyContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: labels.editions).fontWeight(.semibold)
            HStack {
                TextField(title(.locSkillCatalogVersion), text: Binding(
                    get: { browser.historyVersionDraft }, set: { browser.editHistoryVersion(to: $0) }
                ))
                .zcodeTextFieldStyle()
                .onSubmit { browser.searchHistoryVersion() }
                Button(title(.locSearch)) { browser.searchHistoryVersion() }.controlSize(.small)
            }
            if browser.historyStatus == .loading {
                ProgressView().controlSize(.small)
            } else if let history = browser.history {
                let revision = browser.historyRevision
                pageControls(previous: browser.hasPreviousHistoryPage, next: history.nextCursor != nil) { forward in
                    browser.navigateHistory(forward: forward, presented: revision)
                }
                Button(title(.locSkillCatalogCompareVersions)) { browser.compare(presented: revision) }
                    .disabled(!browser.canCompare)
                    .controlSize(.small)
                if browser.previewIDs.count == 2 && browser.previewInHistory { previewContent }
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(history.editions, id: \.editionID) { hit in
                        metadataCard(hit, history: true, revision: revision)
                        if browser.previewIDs == [hit.editionID] && browser.previewInHistory { previewContent }
                    }
                }
            } else if let exact = browser.exactEdition {
                metadataCard(exact.edition, history: true, revision: browser.historyRevision)
                if browser.previewIDs == [exact.edition.editionID] && browser.previewInHistory { previewContent }
            } else if browser.historyStatus != .idle {
                unavailable(title(.locSkillCatalogHistoryUnavailable))
            }
        }
        .padding(.leading, 8)
    }

    /// - Input: at most two exact verified literal body receipts.
    /// - Output: plain selectable text and known stored check observations.
    /// - What: no Markdown interpretation or linked destination is activated.
    /// - Dependencies: body disclosure from this read-only browser only.
    @ViewBuilder private var previewContent: some View {
        if browser.bodyStatus == .loading {
            ProgressView().controlSize(.small)
        } else if !browser.bodies.isEmpty {
            ForEach(browser.bodies, id: \.edition.editionID) { receipt in
                observed(IndexedSkillBodyContent(bodyReceipt: receipt, language: language, palette: palette),
                         edition: receipt.edition.editionID, body: true)
            }
        } else if browser.bodyStatus != .idle {
            unavailable(labels.bodyUnavailable)
        }
    }

    /// - Input: availability of bounded adjacent pages and selection callback.
    /// - Output: previous and next buttons with the recorded availability.
    /// - What: does not manufacture cursors or trigger a body read.
    /// - Dependencies: local browser paging action supplied by the caller.
    private func pageControls(previous: Bool, next: Bool, onSelect: @escaping (Bool) -> Void) -> some View {
        HStack {
            Button(title(.locSkillCatalogPreviousPage)) { onSelect(false) }.disabled(!previous)
            Spacer(minLength: 0)
            Button(title(.locSkillCatalogNextPage)) { onSelect(true) }.disabled(!next)
        }.controlSize(.small)
    }

    /// - Input: catalog localization key.
    /// - Output: its label for the explicitly selected display language.
    /// - What: preserves recorded content separately from translated interface labels.
    /// - Dependencies: AppLocalization and language.
    private func title(_ key: AppLocalizationKey) -> String { AppLocalization.string(key, language: language) }

    /// - Input: localized unavailable or failed-read label.
    /// - Output: a passive status line.
    /// - What: tells the user no current verified result is displayed.
    /// - Dependencies: literal label and reference palette.
    private func unavailable(_ label: String) -> some View {
        Text(verbatim: label).interfaceFont(size: 11).foregroundColor(palette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// - Input: same real card or body plus its exact displayed edition.
    /// - Output: production content and optional offscreen layout observation.
    /// - What: no fixture or observation exists in the ordinary view.
    /// - Dependencies: actual SwiftUI layout.
    @ViewBuilder private func observed<V: View>(_ content: V, edition: Int64, body: Bool) -> some View {
        if let fixture {
            content.onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fixture.presented(edition, body, size)
            }
        } else {
            content
        }
    }
}

private struct IndexedSkillPreviewCaptureStyle: PrimitiveButtonStyle {
    let edition: Int64
    let revision: UUID
    let history: Bool
    let capture: @MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: native primitive button configuration for the exact preview control.
    /// - Output: the normal styled control and its offscreen observation hook.
    /// - What: preserves the actual button's activation and only observes synthetic tests.
    /// - Dependencies: PrimitiveButtonStyle configuration and SkillCatalogIndexFixture.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { capture(edition, revision, history, configuration) }
    }
}

private struct IndexedSkillDisplayIdentity: Hashable {
    let edition: Int64
    let revision: UUID
}
