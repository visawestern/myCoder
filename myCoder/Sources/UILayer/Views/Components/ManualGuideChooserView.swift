import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Offscreen-only observation of the actual chooser's existing controls.
/// No alternate read source, user palette or activation path.
@MainActor
struct ManualGuideChooserNativeFixture {
    let palette: SkillCatalogReferencePalette
    let previewControl: @MainActor (Int64, UUID, PrimitiveButtonStyleConfiguration) -> Void
    let prepareControl: @MainActor (UUID, PrimitiveButtonStyleConfiguration) -> Void
    let preparedGeometry: @MainActor (UUID, CGSize) -> Void
    let taskMetadataControl: (@MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void)?
    let taskMetadataGeometry: (@MainActor (Int64, CGSize) -> Void)?
    let addControl: (@MainActor (UUID, PrimitiveButtonStyleConfiguration) -> Void)?

    /// - Input: synthetic palette and actual native control/layout observation.
    /// - Output: offscreen fixture only when this process is running tests.
    /// - What: observes the real buttons without introducing another action route.
    /// - Dependencies: test-run guard and SwiftUI primitive button configuration.
    init(palette: SkillCatalogReferencePalette,
         previewControl: @escaping @MainActor (Int64, UUID, PrimitiveButtonStyleConfiguration) -> Void,
         prepareControl: @escaping @MainActor (UUID, PrimitiveButtonStyleConfiguration) -> Void,
         preparedGeometry: @escaping @MainActor (UUID, CGSize) -> Void,
         taskMetadataControl: (@MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void)? = nil,
         taskMetadataGeometry: (@MainActor (Int64, CGSize) -> Void)? = nil,
         addControl: (@MainActor (UUID, PrimitiveButtonStyleConfiguration) -> Void)? = nil) {
        precondition(TestRunDetector.isRunningTests)
        self.palette = palette
        self.previewControl = previewControl
        self.prepareControl = prepareControl
        self.preparedGeometry = preparedGeometry
        self.taskMetadataControl = taskMetadataControl
        self.taskMetadataGeometry = taskMetadataGeometry
        self.addControl = addControl
    }
}

/// Composer-owned browser, not Settings. Only visible metadata and one
/// explicitly disclosed body can be read; no seed, install, comparison, shelf
/// mutation, automatic clipboard, automatic draft edit, or provider action is mounted.
@MainActor
struct ManualGuideChooserView: View {
    let session: ManualGuideChooserSession
    let currentOwner: @MainActor () -> ComposerCommandPresentationOwner?
    let canDisplayPrepared: @MainActor () -> Bool
    private let appendPrepared: (@MainActor (UUID) -> Bool)?
    private let fixture: ManualGuideChooserNativeFixture?
    @Environment(\.dismiss) private var dismiss
    private var browser: SkillCatalogIndexBrowser { session.browser }
    private var labels: ManualGuideChooserLabels { .localized(session.language) }
    private var indexLabels: SkillCatalogIndexLabels { .localized(session.language) }
    private var palette: SkillCatalogReferencePalette { fixture?.palette ?? .current }

    /// - Input: exact chooser session and its current owner/display witnesses.
    /// - Output: ordinary view or the same view with test-only layout observation.
    /// - What: production keeps the existing UI and verified read-only actions.
    /// - Dependencies: exact session and optional synthetic fixture.
    init(session: ManualGuideChooserSession,
         currentOwner: @escaping @MainActor () -> ComposerCommandPresentationOwner?,
         canDisplayPrepared: @escaping @MainActor () -> Bool,
         fixture: ManualGuideChooserNativeFixture? = nil,
         appendPrepared: (@MainActor (UUID) -> Bool)? = nil) {
        self.session = session
        self.currentOwner = currentOwner
        self.canDisplayPrepared = canDisplayPrepared
        self.fixture = fixture
        self.appendPrepared = appendPrepared
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: labels.title).font(.headline)
                    Text(verbatim: session.chatTitle).font(.subheadline)
                }
                Spacer()
                Button(labels.close) {
                    session.close()
                    dismiss()
                }
            }
            Text(verbatim: labels.description).font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(title(.locSearchSkills), text: Binding(get: { browser.draft.text }, set: { value in
                    perform { browser.edit(\.text, to: value) }
                }))
                .onSubmit { perform { browser.search() } }
                Button(title(.locSearch)) { perform { browser.search() } }
            }
            taskMetadataControls
            ScrollView {
                taskMetadataResults
                if browser.pageStatus == .loading { ProgressView().controlSize(.small) }
                else if let page = browser.page {
                    let revision = browser.pageRevision
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: indexLabels.displayed + String(page.hits.count)).font(.caption)
                        pageControls(previous: browser.hasPreviousPage, next: page.nextCursor != nil) {
                            let forward = $0
                            perform { browser.navigatePage(forward: forward, presented: revision) }
                        }
                        if page.hits.isEmpty { Text(verbatim: title(.locSkillCatalogNoMatches)) }
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(page.hits, id: \.editionID) { hit in
                                card(hit, history: false, revision: revision)
                                if browser.historyGuideID?.utf8.elementsEqual(hit.guideID.utf8) == true { historyList }
                            }
                        }
                    }
                } else if browser.pageStatus != .idle { Text(verbatim: labels.unavailable) }
            }
        }
        .padding(16)
        .frame(minWidth: 540, idealWidth: 670, minHeight: 420, idealHeight: 580)
        .onAppear { perform { browser.search() } }
        .onDisappear { session.close() }
    }

    /// - Input: existing explicit local search text and separately declared stack field.
    /// - Output: a bounded metadata-only manual task search and inert edition identities.
    /// - What: no automatic task search, body disclosure, install or authorization.
    /// - Dependencies: existing localized labels, exact chooser session and owner.
    @ViewBuilder private var taskMetadataControls: some View {
        let local = SkillCatalogManualReferenceLabels.localized(session.language)
        HStack {
            TextField(local.stack, text: Binding(get: { session.taskStack }, set: { value in
                guard session.allowsInteraction(currentOwner: currentOwner()) else { return }
                session.editTaskStack(value)
            }))
            taskMetadataButton
        }
    }

    /// - Input: actual visible manual form and optional synthetic primitive observation.
    /// - Output: real localized explicit metadata search button.
    /// - What: observe the same production action and actual enabled state; no alternate route.
    /// - Dependencies: existing session, native primitive style fixture.
    @ViewBuilder private var taskMetadataButton: some View {
        let button = Button(indexLabels.suggestion) { session.searchTaskMetadata(currentOwner: currentOwner) }
            .disabled(session.taskStack.isEmpty || browser.draft.text.isEmpty || session.taskMetadataStatus == .loading)
            .accessibilityIdentifier("manual.guide.taskMetadata")
        if let capture = fixture?.taskMetadataControl {
            button.buttonStyle(ManualGuideTaskMetadataCaptureStyle(capture: capture))
        } else { button }
    }

    /// - Input: actual manual task-search result and current owner.
    /// - Output: independently scrollable metadata cards; stale visit not displayed.
    /// - What: a bounded result cannot squeeze the existing chooser out of its sheet.
    /// - Dependencies: existing exact view visit and published task metadata.
    @ViewBuilder private var taskMetadataResults: some View {
        let local = SkillCatalogManualReferenceLabels.localized(session.language)
        if session.taskMetadataStatus == .loading { ProgressView().controlSize(.small) }
        else if canDisplayPrepared(), let suggestions = session.displayedTaskMetadata(currentOwner: currentOwner()) {
            Text(verbatim: indexLabels.currentAtRead + " · " + indexLabels.checksNotLoaded).font(.caption)
            if suggestions.isEmpty { Text(verbatim: title(.locSkillCatalogNoMatches)).font(.caption) }
            ForEach(suggestions, id: \.edition.editionID) { item in
                taskMetadataCard(item, labels: local)
            }
        } else if session.taskMetadataStatus == .unavailable { Text(verbatim: labels.unavailable).font(.caption) }
    }

    /// - Input: one exact manually suggested metadata edition and localized field labels.
    /// - Output: literal source/version/digest and observed query topics, no action control.
    /// - What: display-only metadata, no rendered link, unselected body or selection.
    /// - Dependencies: exact stored edition projection.
    @ViewBuilder private func taskMetadataCard(_ item: TaskGuidanceMetadataShortlist.Suggestion,
                                                labels: SkillCatalogManualReferenceLabels) -> some View {
        let rendered = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: item.title ?? item.edition.guideID).bold()
            Text(verbatim: item.edition.guideID + " · " + item.edition.versionLabel)
            Text(verbatim: item.edition.sourceOrigin + " · " + item.edition.sourceLocator)
            Text(verbatim: indexLabels.sourceRevision + ": " + item.edition.sourceRevision)
            Text(verbatim: "SHA-256 " + item.edition.bodySHA256)
            Text(verbatim: labels.task + ": " + item.matchedTopics.map(\.token).joined(separator: ", "))
            if let stack = item.exactDeclaredStack { Text(verbatim: labels.stack + ": " + stack) }
        }.font(.caption).textSelection(.enabled)
        if let capture = fixture?.taskMetadataGeometry {
            rendered.onGeometryChange(for: CGSize.self) { $0.size } action: { capture(item.edition.editionID, $0) }
        } else { rendered }
    }

    /// - Input: actual current history metadata for this visible guide.
    /// - Output: bounded exact version cards and explicit version search.
    /// - What: never compares or loads unselected bodies.
    /// - Dependencies: existing browser's history revisions.
    @ViewBuilder private var historyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(title(.locSkillCatalogVersion), text: Binding(get: { browser.historyVersionDraft }, set: { value in
                    perform { browser.editHistoryVersion(to: value) }
                }))
                .onSubmit { perform { browser.searchHistoryVersion() } }
                Button(title(.locSearch)) { perform { browser.searchHistoryVersion() } }
            }
            if browser.historyStatus == .loading { ProgressView().controlSize(.small) }
            else if let history = browser.history {
                let revision = browser.historyRevision
                pageControls(previous: browser.hasPreviousHistoryPage, next: history.nextCursor != nil) {
                    let forward = $0
                    perform { browser.navigateHistory(forward: forward, presented: revision) }
                }
                ForEach(history.editions, id: \.editionID) { card($0, history: true, revision: revision) }
            } else if let selected = browser.exactEdition {
                card(selected.edition, history: true, revision: browser.historyRevision)
            } else if browser.historyStatus != .idle { Text(verbatim: labels.unavailable) }
        }
        .padding(.leading, 10)
    }

    /// - Input: exact displayed head or stored edition and its list revision.
    /// - Output: inert metadata and explicit Read/Prepare controls.
    /// - What: older callbacks cannot select another version; only one body is disclosed.
    /// - Dependencies: existing metadata/body content and manual preview ticket.
    private func card(_ hit: VersionedSkillSearchHit, history: Bool, revision: UUID) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            IndexedSkillMetadataContent(hit: hit, language: session.language, palette: palette)
            HStack {
                previewButton(hit, history: history, revision: revision)
                if !history {
                    Button(indexLabels.editions) {
                        perform { browser.toggleHistory(hit.editionID, presented: revision) }
                    }
                }
            }.controlSize(.small)
            if browser.previewIDs == [hit.editionID], browser.previewInHistory == history {
                if browser.bodyStatus == .loading { ProgressView().controlSize(.small) }
                else if let preview = browser.manualPreview {
                    IndexedSkillBodyContent(bodyReceipt: preview.body, language: session.language, palette: palette)
                    prepareButton(preview)
                    if session.preparing { ProgressView().controlSize(.small) }
                    if session.unavailable { Text(verbatim: labels.unavailable).font(.caption) }
                    if canDisplayPrepared(), let text = session.preparedText {
                        Text(verbatim: labels.prepared).font(.caption).bold()
                        preparedText(text, preview: preview.id)
                        if session.hasDraftTarget, let appendPrepared {
                            addButton(preview.id, append: appendPrepared)
                        }
                    }
                } else if browser.bodyStatus != .idle { Text(verbatim: labels.unavailable) }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(palette.border, lineWidth: 1))
    }

    /// - Input: actual edition and displayed list revision.
    /// - Output: the real preview button or an offscreen observation of that same button.
    /// - What: one explicit action guarded by the current owner and exact browser revision.
    /// - Dependencies: chooser browser and optional native fixture.
    @ViewBuilder private func previewButton(_ hit: VersionedSkillSearchHit, history: Bool, revision: UUID) -> some View {
        let button = Button(indexLabels.preview) {
            perform { browser.togglePreview(hit.editionID, inHistory: history, presented: revision) }
        }.disabled(hit.bodySHA256 == nil)
        if let fixture {
            button.buttonStyle(ManualGuideChooserCaptureStyle { fixture.previewControl(hit.editionID, revision, $0) })
        } else { button }
    }

    /// - Input: the one exact disclosed preview selected by the actual browser.
    /// - Output: actual user prepare control, observed only in a synthetic fixture.
    /// - What: no clipboard, insertion or transmission action.
    /// - Dependencies: same verified session and preview receipt.
    @ViewBuilder private func prepareButton(_ preview: ManualGuideBrowserPreview) -> some View {
        let button = Button(labels.prepare) { session.prepare(preview, currentOwner: currentOwner) }
            .disabled(session.preparing)
            .accessibilityIdentifier("manual.guide.prepare")
        if let fixture {
            button.buttonStyle(ManualGuideChooserCaptureStyle { fixture.prepareControl(preview.id, $0) })
        } else { button }
    }

    /// - Input: actual already prepared literal and exact visible preview.
    /// - Output: one explicit draft-only Add button, never an automatic send.
    /// - What: uses the live launcher and chooser validation; the fixture observes this same control.
    /// - Dependencies: real native button and exact preview identity.
    @ViewBuilder private func addButton(_ preview: UUID, append: @escaping @MainActor (UUID) -> Bool) -> some View {
        let button = Button(labels.addToDraft) {
            guard canDisplayPrepared(), append(preview) else { return }
            session.close()
            dismiss()
        }
        .accessibilityIdentifier("manual.guide.addToDraft")
        if let capture = fixture?.addControl {
            button.buttonStyle(ManualGuideChooserCaptureStyle { capture(preview, $0) })
        } else { button }
    }

    /// - Input: already validated literal reference text and exact preview identity.
    /// - Output: plain selectable text, with test-only geometry if injected.
    /// - What: no interpreted links or automatic copy, and no text interception.
    /// - Dependencies: same SwiftUI Text view and optional synthetic fixture.
    @ViewBuilder private func preparedText(_ text: String, preview: UUID) -> some View {
        let rendered = Text(verbatim: text).font(.system(size: 12, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        if let fixture {
            rendered.onGeometryChange(for: CGSize.self) { $0.size } action: { fixture.preparedGeometry(preview, $0) }
        } else { rendered }
    }

    /// - Input: an explicit browser control callback from this sheet.
    /// - Output: operation only for the same still-mounted chooser owner.
    /// - What: old navigation and text-field closures cannot reopen a retired local browser.
    /// - Dependencies: live owner admission and chooser lifetime.
    private func perform(_ action: () -> Void) {
        guard session.allowsInteraction(currentOwner: currentOwner()) else { return }
        session.revokePreparation()
        session.revokeTaskMetadata()
        action()
    }

    /// - Input: actual previous/next page availability.
    /// - Output: explicit bounded navigation controls.
    /// - What: never creates cursors or automatically opens a body.
    /// - Dependencies: browser-issued cursor callbacks.
    private func pageControls(previous: Bool, next: Bool, action: @escaping (Bool) -> Void) -> some View {
        HStack {
            Button(title(.locSkillCatalogPreviousPage)) { action(false) }.disabled(!previous)
            Spacer()
            Button(title(.locSkillCatalogNextPage)) { action(true) }.disabled(!next)
        }.controlSize(.small)
    }

    /// - Input: display key and chooser language.
    /// - Output: localized label while edition bytes remain unchanged.
    /// - What: never translates or interprets selected reference content.
    /// - Dependencies: AppLocalization.
    private func title(_ key: AppLocalizationKey) -> String { AppLocalization.string(key, language: session.language) }
}

/// Same real task-search button, capturing enabled state only for the existing offscreen fixture.
@MainActor
private struct ManualGuideTaskMetadataCaptureStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let capture: @MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: native production button configuration and inherited enabled state.
    /// - Output: unchanged label with optional synthetic observation.
    /// - What: the test triggers the existing action, never a bypass.
    /// - Dependencies: SwiftUI primitive button style.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onAppear { capture(enabled, configuration) }
            .onChange(of: enabled) { _, value in capture(value, configuration) }
    }
}

@MainActor
private struct ManualGuideChooserCaptureStyle: PrimitiveButtonStyle {
    let capture: @MainActor (PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: the actual primitive button configuration.
    /// - Output: its normal label and test-only observation.
    /// - What: triggers remain those of the real production button.
    /// - Dependencies: SwiftUI native primitive style.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { capture(configuration) }
    }
}
