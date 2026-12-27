import SwiftUI
import MyCoderStorage

/// Explicit read-only view of already stored memory associated with this
/// selected chat. It never calls the active memory/context preparation.
@MainActor
package struct PassiveStoredProjectMemoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var completedRead: StoredMemoryReadResult?
    @State private var requestID: UUID?
    @State private var readTask: Task<Void, Never>?
    @State private var attempted = false
    @State private var searchDraft = StoredMemorySearchDraft()
    @State private var readVisit = PassiveRecordedFileJournalReadVisit()
    private let fixture: PassiveRecordedEvidenceFixture?

    package init(fixture: PassiveRecordedEvidenceFixture? = nil) { self.fixture = fixture }

    private var scope: PassiveRecordedFileJournalScope? {
        .init(sessionID: appState.selectedSession?.id,
              projectRoot: appState.selectedSession?.directory,
              workspaceRoot: appState.selectedWorkspace?.path)
    }

    private var selectionGeneration: UUID { appState.presentation.projectlessBindingSelectionGeneration }

    private var currentSnapshot: PassiveStoredProjectMemory? {
        guard let completedRead,
              completedRead.request.accepts(completedRead.snapshot, at: readControlReceipt(),
                                            draft: searchDraft) else { return nil }
        return completedRead.snapshot
    }

    package var body: some View {
        let presented = readControlReceipt()
        return VStack(alignment: .leading, spacing: 4) {
            PassiveRecordedFileJournalReadButton(title: fixture?.label("Read stored memory for this chat") ?? L.t("Read stored memory for this chat"),
                presented: presented, pending: requestID != nil, onRead: readLatest)
                .modifier(PassiveRecordedEvidenceButtonStyle(fixture: fixture, control: .memory, visit: presented?.authority.requestID, enabled: presented != nil && requestID == nil))
                .interfaceFont(size: 10, weight: .semibold)
            if let fixture {
                searchControls(presented: presented, language: fixture.language,
                    style: PassiveRecordedEvidenceCaptureStyle(fixture: fixture, control: .search, visit: searchDraft.visit, enabled: presented != nil && requestID == nil && searchDraft.query != nil),
                    captureDraft: fixture.captureDraft)
            } else {
                searchControls(presented: presented, language: LocalizationRuntime.currentLanguage, style: DefaultButtonStyle())
            }
            if requestID != nil {
                Text(fixture?.label("Loading…") ?? L.t("Loading…")).interfaceFont(size: 10)
            } else if let snapshot = currentSnapshot {
                memory(snapshot)
            } else if attempted {
                Text(fixture?.label("Stored memory unavailable for this chat") ?? L.t("Stored memory unavailable for this chat"))
                    .interfaceFont(size: 10)
                    .foregroundColor(fixture?.memoryPalette.textMuted ?? Color.mimo.textMuted)
            }
        }
        .onChange(of: scope) { _, _ in resetOwner() }
        .onChange(of: sceneID) { _, _ in resetOwner() }
        .onChange(of: selectionGeneration) { _, _ in resetOwner() }
        .onChange(of: appState.workspaceSceneBackendVisit) { _, _ in resetOwner() }
        .onDisappear { resetOwner() }
    }

    /// - Input: current owner and existing explicit search presentation style.
    /// - Output: the same live draft and real Button for production or a fixture.
    /// - What: changing the fixture appearance does not change the read path.
    /// - Dependencies: the existing owner-bound editor and search action.
    private func searchControls<Style: PrimitiveButtonStyle>(presented: PassiveRecordedFileJournalReadReceipt?,
        language: AppLanguage, style: Style, captureDraft: (@MainActor (UUID, Binding<String>) -> Void)? = nil) -> some View {
        StoredMemorySearchControls(draft: searchDraft, canSearch: presented != nil && requestID == nil,
            language: language, style: style, onEdit: { editSearch($0, presented: presented) },
            onSearch: { query, visit in readSearch(query, visit: visit, presented: presented) },
            captureDraft: captureDraft, captureDraftRefreshID: presented?.authority.requestID)
            .disabled(presented == nil)
    }

    /// - Input: current displayed scene and actual prepared bridge.
    /// - Output: immutable owner receipt for manual read controls.
    /// - What: captures backend visit separately from the rendered selection.
    /// - Dependencies: prepared read generation and one-use local visit.
    private func readControlReceipt() -> PassiveRecordedFileJournalReadReceipt? {
        let bridge = appState.databaseBridge
        return readVisit.receipt(sceneID: sceneID, selectionGeneration: selectionGeneration,
            backendVisit: appState.workspaceSceneBackendVisit, scope: scope,
            generation: bridge.db.startupReadReceipt, bridgeIdentity: ObjectIdentifier(bridge))
    }

    /// - Input: literal text edited in the presented local search field.
    /// - Output: new draft and no pending previous search result.
    /// - What: ignores a stale selection's input; edits never initiate a read.
    /// - Dependencies: exact rendered owner, draft visit and local reset.
    private func editSearch(_ value: String, presented: PassiveRecordedFileJournalReadReceipt?) {
        guard let presented, presented == readControlReceipt() else { return }
        if searchDraft.setText(value) { resetReadState() }
    }

    /// - Input: explicit search Button, captured draft and captured read receipt.
    /// - Output: one manual literal read only under the current owner.
    /// - What: old draft or owner cannot choose a successor; no load on edit.
    /// - Dependencies: current draft and one-use display visit.
    private func readSearch(_ query: PassiveStoredMemorySearchQuery, visit: UUID,
                            presented: PassiveRecordedFileJournalReadReceipt?) {
        guard let presented, searchDraft.accepts(query, presentedVisit: visit) else { return }
        beginRead(.init(owner: presented, kind: .search(query, draftVisit: visit)))
    }

    /// - Input: exact read Button receipt, not a subsequently selected chat.
    /// - Output: one latest-record read when the receipt is still current.
    /// - What: old controls cannot reset a successor's draft or start a read.
    /// - Dependencies: one-use display visit.
    private func readLatest(_ presented: PassiveRecordedFileJournalReadReceipt) {
        beginRead(.init(owner: presented, kind: .latest))
    }

    /// - Input: explicit request captured by its current rendered control.
    /// - Output: one bounded stored preview owned by the exact admitted visit.
    /// - What: revalidates before starting detached SQL and before displaying its result.
    /// - Dependencies: current backend visit, prepared bridge and local request state.
    private func beginRead(_ request: StoredMemoryPresentedRead) {
        let current = readControlReceipt()
        guard readVisit.consume(request.owner, current: current, hasPendingRead: requestID != nil) else { return }
        resetReadState()
        if case .latest = request.kind { searchDraft.invalidate() }
        attempted = true
        let bridge = appState.databaseBridge
        let authority = request.owner.authority
        let id = UUID()
        requestID = id
        readTask = Task { @MainActor in
            defer {
                if requestID == id {
                    requestID = nil
                    readTask = nil
                }
            }
            guard !Task.isCancelled, requestID == id,
                  request.isCurrent(at: readControlReceipt(), draft: searchDraft) else { return }
            let result = await Task.detached(priority: .userInitiated) {
                try? bridge.db.readPassiveStoredProjectMemory(scope: authority.scope,
                    expectedGeneration: authority.generation, search: request.kind.query) // best-effort: failed read displays unavailable.
            }.value
            guard !Task.isCancelled, requestID == id, let result,
                  request.accepts(result, at: readControlReceipt(), draft: searchDraft) else { return }
            completedRead = .init(request: request, snapshot: result)
        }
    }

    /// - Input: local draft edit, departure or a newly admitted manual read.
    /// - Output: no retained prior pending read or presented result.
    /// - What: cancels local display only; no change to stored memory or context.
    /// - Dependencies: SwiftUI view-owned state.
    private func resetReadState() {
        readTask?.cancel()
        readTask = nil
        requestID = nil
        completedRead = nil
        attempted = false
    }

    /// - Input: departure, hide or a changed owner.
    /// - Output: no retained search text, old control or result from the earlier visit.
    /// - What: coalesced same-ID owner changes still rotate the delivery boundary.
    /// - Dependencies: local visit, search draft and request reset.
    private func resetOwner() {
        readVisit.invalidate()
        searchDraft.invalidate()
        resetReadState()
    }

    /// - Input: already validated selected snapshot.
    /// - Output: recorded categories, bounded contents, source/date fields and honest limitations.
    /// - What: no action link, no assertion these facts were used or independently verified.
    /// - Dependencies: bounded storage projection.
    private func memory(_ snapshot: PassiveStoredProjectMemory) -> some View {
        StoredProjectMemoryContent(rows: snapshot.rows, hasEarlierRecords: snapshot.hasEarlierRecords,
            hasOmittedInvalidSources: snapshot.hasOmittedInvalidSources, language: fixture?.language ?? LocalizationRuntime.currentLanguage,
            palette: fixture?.memoryPalette ?? StoredProjectMemoryPalette(textPrimary: Color.mimo.textPrimary,
                textSecondary: Color.mimo.textSecondary, textMuted: Color.mimo.textMuted),
            isSearch: snapshot.search != nil)
            .onAppear { fixture?.presentMemory(snapshot, true) }
            .onDisappear { fixture?.presentMemory(snapshot, false) }
    }
}

/// A stored-memory read can never adopt a later visit after admission.
package struct StoredMemoryPresentedRead: Sendable {
    package enum Kind: Sendable {
        case latest
        case search(PassiveStoredMemorySearchQuery, draftVisit: UUID)

        package var query: PassiveStoredMemorySearchQuery? {
            switch self {
            case .latest: nil
            case .search(let query, _): query
            }
        }
    }

    package let owner: PassiveRecordedFileJournalReadReceipt
    package let kind: Kind

    /// - Input: the actual rendered control's owner plus optional typed draft.
    /// - Output: immutable request facts for the one-use manual read.
    /// - What: avoids recapturing a successor's scope.
    /// - Dependencies: existing passive owner receipt.
    package init(owner: PassiveRecordedFileJournalReadReceipt, kind: Kind) {
        self.owner = owner
        self.kind = kind
    }

    /// - Input: fresh rendered visit and local draft after control consumption.
    /// - Output: whether the exact owner and query are still current.
    /// - What: ignores the rotated one-use nonce, not the backend epoch or byte-exact scope.
    /// - Dependencies: captured authority, current owner and draft.
    package func isCurrent(at current: PassiveRecordedFileJournalReadReceipt?,
                           draft: StoredMemorySearchDraft) -> Bool {
        guard let current, owner.backendVisit == current.backendVisit else { return false }
        let authority = current.authority
        guard owner.authority.matchesOwner(sceneID: authority.sceneID,
            selectionGeneration: authority.selectionGeneration, scope: authority.scope,
            generation: authority.generation, bridgeIdentity: authority.bridgeIdentity) else { return false }
        if case .search(let query, let visit) = kind {
            return draft.accepts(query, presentedVisit: visit)
        }
        return true
    }

    /// - Input: captured SQL snapshot, fresh visit and local draft.
    /// - Output: exact stale/foreign-data delivery decision.
    /// - What: lookup/delivery use the original query and prepared generation; no new read.
    /// - Dependencies: already projected storage value and owner comparison.
    package func accepts(_ snapshot: PassiveStoredProjectMemory, at current: PassiveRecordedFileJournalReadReceipt?,
                         draft: StoredMemorySearchDraft) -> Bool {
        snapshot.scope == owner.authority.scope && snapshot.generation == owner.authority.generation
            && snapshot.search == kind.query && isCurrent(at: current, draft: draft)
    }
}

private struct StoredMemoryReadResult {
    let request: StoredMemoryPresentedRead
    let snapshot: PassiveStoredProjectMemory
}

/// Explicit appearance for the actual passive memory content.
package struct StoredProjectMemoryPalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color
}

/// Presentation-only metadata labels from the existing stored message and
/// record, with explicit unknowns. No inference of authorship or verification.
package struct StoredProjectMemoryLabels: Equatable {
    package let category: String
    package let sourceRole: String
    package let sourceID: String
    package let sourceTime: String
    package let createdTime: String
    package let updatedTime: String
    package let verifiedOutcome: String

    package init(row: PassiveStoredProjectMemory.Row, language: AppLanguage) {
        let unknown = LocalizationRuntime.t(AppLocalizationKey.locSkillCatalogNotRecorded.rawValue, language: language)
        let categoryKey: String
        switch row.recordedKind {
        case .fact: categoryKey = "Stored category: fact"
        case .decision: categoryKey = "Stored category: decision"
        case .preference: categoryKey = "Stored category: preference"
        case .task: categoryKey = "Stored category: task"
        case nil: categoryKey = "Stored category"
        }
        let categoryText = LocalizationRuntime.t(categoryKey, language: language)
        category = row.recordedKind == nil ? categoryText + ": " + unknown : categoryText
        let role: String
        switch row.sourceRole {
        case .user: role = LocalizationRuntime.t("User message", language: language)
        case .assistant: role = LocalizationRuntime.t("Assistant message", language: language)
        case .system: role = LocalizationRuntime.t("System message", language: language)
        case nil: role = unknown
        }
        sourceRole = LocalizationRuntime.t("Existing stored source message role", language: language) + ": " + role
        sourceID = LocalizationRuntime.t("Recorded source message ID", language: language) + ": " + row.sourceMessageID
        sourceTime = LocalizationRuntime.t("Existing stored source message time (UTC)", language: language) + ": " + (row.sourceMessageUTC ?? unknown)
        createdTime = LocalizationRuntime.t("Memory record created (UTC)", language: language) + ": " + (row.recordedCreatedUTC ?? unknown)
        updatedTime = LocalizationRuntime.t("Memory record updated (UTC)", language: language) + ": " + (row.recordedUpdatedUTC ?? unknown)
        verifiedOutcome = LocalizationRuntime.t("Verified outcome", language: language) + ": " + unknown
    }

    /// - Input: explicitly selected display language. - Output: current-source caveat.
    /// - What: no claim of immutable source or verified outcome. - Dependencies: localization.
    package static func provenanceNote(language: AppLanguage) -> String {
        LocalizationRuntime.t(
            "Source metadata is read from the existing message, which may have changed. It does not prove the statement's author, outcome or use in a request.",
            language: language)
    }
}

/// Actual selected-memory display, after the manual owner's receipt has
/// been admitted. No app state, database, file access or actions in this leaf.
package struct StoredProjectMemoryContent: View {
    package let rows: [PassiveStoredProjectMemory.Row]
    package let hasEarlierRecords: Bool
    package let hasOmittedInvalidSources: Bool
    package let language: AppLanguage
    package let palette: StoredProjectMemoryPalette
    package var isSearch = false

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: LocalizationRuntime.t(
                "Only stored records with an existing source message in this chat are shown.", language: language))
                .interfaceFont(size: 9)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: StoredProjectMemoryLabels.provenanceNote(language: language))
                .interfaceFont(size: 9)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if isSearch {
                Text(verbatim: StoredMemorySearchLabels.localized(language).notice)
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if rows.isEmpty {
                Text(verbatim: isSearch ? StoredMemorySearchLabels.localized(language).empty
                    : LocalizationRuntime.t("No stored memory with a known source in this chat", language: language))
                    .interfaceFont(size: 10)
                    .foregroundColor(palette.textMuted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { row in
                            StoredProjectMemoryRow(row: row, language: language, palette: palette)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            if hasEarlierRecords && !isSearch {
                Text(verbatim: LocalizationRuntime.t("Limited to the latest 50 matching stored records", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
            if hasOmittedInvalidSources {
                Text(verbatim: LocalizationRuntime.t("Some source identities were invalid and omitted", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
        }
    }
}

package struct StoredProjectMemoryRow: View {
    package let row: PassiveStoredProjectMemory.Row
    package let language: AppLanguage
    package let palette: StoredProjectMemoryPalette

    package var body: some View {
        let labels = StoredProjectMemoryLabels(row: row, language: language)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: labels.category)
                .foregroundColor(palette.textSecondary)
            if let preview = row.preview {
                Text(verbatim: preview)
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(6)
                    .help(Text(verbatim: preview))
                if row.previewTruncated {
                    line(LocalizationRuntime.t("Stored preview shortened", language: language))
                }
            } else {
                Text(verbatim: LocalizationRuntime.t("Stored preview unavailable or beyond byte limit", language: language))
                    .foregroundColor(palette.textMuted)
            }
            line(labels.sourceRole)
            line(labels.sourceID)
            line(labels.sourceTime)
            line(labels.createdTime)
            line(labels.updatedTime)
            line(labels.verifiedOutcome)
        }
        .interfaceFont(size: 9)
    }

    /// - Input: explicitly labelled metadata. - Output: bounded inert display.
    /// - What: no navigation/action or raw source message content.
    /// - Dependencies: explicit palette and interface font.
    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundColor(palette.textMuted)
            .lineLimit(2)
            .help(Text(verbatim: text))
    }
}
