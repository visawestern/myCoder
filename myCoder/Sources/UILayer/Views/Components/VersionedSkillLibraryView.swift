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
    let shelfControl: (@MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void)?

    init(language: AppLanguage, palette: SkillCatalogReferencePalette,
         presented: @escaping @MainActor (Int64, Bool, CGSize) -> Void,
         previewControl: @escaping @MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void,
         shelfControl: (@MainActor (Int64, UUID, Bool, PrimitiveButtonStyleConfiguration) -> Void)? = nil) {
        precondition(TestRunDetector.isRunningTests)
        self.language = language
        self.palette = palette
        self.presented = presented
        self.previewControl = previewControl
        self.shelfControl = shelfControl
    }
}

/// Read-only indexed local database. The existing installed-skill branch
/// stays operationally separate; this view never mounts it or opens files.
@MainActor
package struct VersionedSkillLibraryView: View {
    @State var browser: SkillCatalogIndexBrowser
    @State private var browseAdmission = SkillLibraryWarmBrowsePolicy()
    @State var provisionTask: Task<Void, Never>?
    @State private var copyTask: Task<Void, Never>?
    @State private var copyVisit = UUID()
    @State private var copyResult: Bool?
    @State var provisionRevision = UUID()
    @State var provisionGeneration: DatabaseStartupReadReceipt?
    @State var provisionReport: VersionedManualSkillProvisioningReport?
    @State var provisionPending = false
    @State var provisionFailed = false
    let database: DatabaseManager?
    let provisioner: VersionedManualSkillSeedProvisioner?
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
    var palette: SkillCatalogReferencePalette { fixture?.palette ?? .current }
    private var labels: SkillCatalogIndexLabels { .localized(language) }
    private var shelfLabels: SkillShelfLabels { .localized(language) }
    var libraryLabels: VersionedSkillLibraryLabels { .localized(language) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title(.locSkillCatalogReferenceDescription))
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if database != nil { provisioningStatus }
            browseControls.disabled(browser.shelfUpdating)
            if browser.shelfWriteFailed { unavailable(shelfLabels.unavailable) }
            if browser.pageStatus == .loading {
                ProgressView().controlSize(.small)
            } else if let page = browser.page {
                pageContent(page, revision: browser.pageRevision)
            } else if browser.pageStatus != .idle {
                unavailable(title(.locSkillCatalogReferenceUnavailable))
            }
        }
        .onAppear {
            browseAdmission = SkillLibraryWarmBrowsePolicy()
            browser.search()
        }
        .onChange(of: browser.page) { _, page in
            if database != nil, let page, browseAdmission.shouldProbe(for: page) {
                prepareReviewedLibrary(automaticPage: page)
            }
        }
        .onChange(of: browser.previewIDs) { _, _ in revokeCopyStatus() }
        .onDisappear {
            browser.close()
            revokeProvisionPresentation()
            revokeCopyStatus()
        }
    }

    /// - Input: manually typed search and exact metadata selectors.
    /// - Output: a single submitted query, not updates to operational skill settings.
    /// - What: editing invalidates prior controls; Search/Return explicitly retrieves metadata.
    /// - Dependencies: SkillCatalogSearchDraft.
    private var browseControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding(get: { browser.draft.shelfVisibility }, set: { browser.selectShelf($0) })) {
                Text(verbatim: shelfLabels.visible).tag(VersionedSkillSearchQuery.ShelfVisibility.visible)
                Text(verbatim: shelfLabels.hidden).tag(VersionedSkillSearchQuery.ShelfVisibility.hidden)
            } label: { Text(verbatim: libraryLabels.library) }
            .controlSize(.small)
            Text(verbatim: shelfLabels.scope).interfaceFont(size: 11).foregroundColor(palette.textMuted)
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
        styledField(TextField(label, text: Binding(
            get: { browser.draft[keyPath: key] }, set: { browser.edit(key, to: $0) }
        )))
        .onSubmit { browser.search() }
    }

    /// - Input: the actual text field and its existing browser bindings.
    /// - Output: production style or fixture-only native neutral border.
    /// - What: a synthetic mount does not consult process-global user theme preferences.
    /// - Dependencies: existing TextField and explicit offscreen fixture.
    @ViewBuilder private func styledField<V: View>(_ field: V) -> some View {
        if fixture == nil { field.zcodeTextFieldStyle() }
        else { field.textFieldStyle(.roundedBorder) }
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
                    shelfButton(hit, revision: revision)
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

    /// - Input: one current card and exact rendered page revision.
    /// - Output: a reversible personal shelf preference control.
    /// - What: the reviewed guide and operational selection remain unchanged.
    /// - Dependencies: user activation and exact browser-side/storage-side receipts.
    @ViewBuilder private func shelfButton(_ hit: VersionedSkillSearchHit, revision: UUID) -> some View {
        let hidden = browser.draft.shelfVisibility == .visible
        let button = Button(hidden ? shelfLabels.hide : shelfLabels.restore) {
            browser.setShelfHidden(hidden, editionID: hit.editionID, presented: revision)
        }
        .disabled(browser.shelfUpdating)
        if let capture = fixture?.shelfControl {
            button.buttonStyle(IndexedSkillPreviewCaptureStyle(edition: hit.editionID, revision: revision,
                history: hidden, capture: capture))
        } else {
            button
        }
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
                styledField(TextField(title(.locSkillCatalogVersion), text: Binding(
                    get: { browser.historyVersionDraft }, set: { browser.editHistoryVersion(to: $0) }
                )))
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
                if database != nil, browser.bodies.count == 1 {
                    let labels = PersonalSkillNotesLabels.localized(language)
                    Button(labels.copy) { savePersonalCopy(receipt) }
                        .controlSize(.small)
                        .disabled(copyTask != nil
                            || PersonalSkillNoteInput(title: receipt.edition.name, text: receipt.markdown) == nil)
                    if let copyResult {
                        Text(verbatim: copyResult ? labels.copied : title(.locSkillCatalogReferenceUnavailable))
                            .interfaceFont(size: 11)
                    }
                }
            }
        } else if browser.bodyStatus != .idle {
            unavailable(labels.bodyUnavailable)
        }
    }

    /// - Input: the user explicitly requests a private copy of the currently disclosed edition.
    /// - Output: an exact saved copy or a failure in the same preview visit.
    /// - What: no automatic copying, selection into chat, provider, tool, file, or permission change.
    /// - Dependencies: current passive browser receipt and the storage-side exact-copy guard.
    private func savePersonalCopy(_ receipt: VersionedSkillEditionBody) {
        guard copyTask == nil, let database, browser.bodies.contains(receipt) else { return }
        let visit = UUID()
        copyVisit = visit
        copyResult = nil
        copyTask = Task {
            let saved = await Task.detached(priority: .userInitiated) {
                do {
                    try database.saveExplicitPersonalSkillCopy(receipt)
                    return true
                } catch {
                    return false
                }
            }.value
            guard !Task.isCancelled, copyVisit == visit else { return }
            copyTask = nil
            guard browser.bodies.contains(receipt) else { return }
            copyResult = saved
        }
    }

    /// - Input: closing or changing the explicitly open reference.
    /// - Output: no result can display under a different edition.
    /// - What: revokes view state only; an already authorized atomic personal write may finish.
    /// - Dependencies: visit token and local task handle.
    private func revokeCopyStatus() {
        copyVisit = UUID()
        copyTask?.cancel()
        copyTask = nil
        copyResult = nil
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
    func title(_ key: AppLocalizationKey) -> String { AppLocalization.string(key, language: language) }

    /// - Input: localized unavailable or failed-read label.
    /// - Output: a passive status line.
    /// - What: tells the user no current verified result is displayed.
    /// - Dependencies: literal label and reference palette.
    func unavailable(_ label: String) -> some View {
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

/// First observation in one explicit Skills visit; does not implement any import.
struct SkillLibraryWarmBrowsePolicy {
    private var hasObservedPage = false

    /// - Input: a real, completed SQLite metadata page.
    /// - Output: whether to inspect cheap database metadata before considering preparation.
    /// - What: populated shelves never replay bundled bodies merely because the app restarted.
    /// - Dependencies: the exact default browse query and the bounded page state.
    mutating func shouldProbe(for page: VersionedSkillSearchPage) -> Bool {
        guard !hasObservedPage else { return false }
        hasObservedPage = true
        return page.query == SkillCatalogSearchDraft().query
            && page.hits.isEmpty && page.nextCursor == nil && !page.hasMore
    }
}
