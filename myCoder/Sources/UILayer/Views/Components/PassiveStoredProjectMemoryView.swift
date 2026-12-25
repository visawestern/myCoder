import SwiftUI
import MyCoderStorage

/// Explicit read-only view of already stored memory associated with this
/// selected chat. It never calls the active memory/context preparation.
@MainActor
package struct PassiveStoredProjectMemoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var snapshot: PassiveStoredProjectMemory?
    @State private var snapshotAuthority: PassiveRecordedFileJournalDeliveryAuthority?
    @State private var requestID: UUID?
    @State private var readTask: Task<Void, Never>?
    @State private var attempted = false
    @State private var searchDraft = StoredMemorySearchDraft()
    @State private var snapshotSearchVisit: UUID?

    private var scope: PassiveRecordedFileJournalScope? {
        .init(sessionID: appState.selectedSession?.id,
              projectRoot: appState.selectedSession?.directory,
              workspaceRoot: appState.selectedWorkspace?.path)
    }

    private var selectionGeneration: UUID { appState.presentation.projectlessBindingSelectionGeneration }

    private var currentSnapshot: PassiveStoredProjectMemory? {
        let bridge = appState.databaseBridge
        guard let snapshot, let authority = snapshotAuthority,
              authority.matchesOwner(sceneID: sceneID, selectionGeneration: selectionGeneration, scope: scope,
                                     generation: bridge.db.startupReadReceipt, bridgeIdentity: ObjectIdentifier(bridge)),
              snapshot.scope == authority.scope, snapshot.generation == authority.generation else { return nil }
        if let search = snapshot.search {
            guard let visit = snapshotSearchVisit, searchDraft.accepts(search, presentedVisit: visit) else { return nil }
        }
        return snapshot
    }

    package var body: some View {
        let presentedOwner = currentSearchOwner(visit: searchDraft.visit)
        return VStack(alignment: .leading, spacing: 4) {
            Button(L.t("Read stored memory for this chat"), action: readMemory)
                .buttonStyle(HandCursorButtonStyle())
                .interfaceFont(size: 10, weight: .semibold)
                .disabled(sceneID == nil || scope == nil || requestID != nil)
            StoredMemorySearchControls(draft: searchDraft, canSearch: presentedOwner != nil && requestID == nil,
                language: LocalizationRuntime.currentLanguage, style: DefaultButtonStyle(), onEdit: editSearch,
                onSearch: { query, visit in readSearch(query, visit: visit, presentedOwner: presentedOwner) })
            if requestID != nil {
                Text(L.t("Loading…")).interfaceFont(size: 10)
            } else if let snapshot = currentSnapshot {
                memory(snapshot)
            } else if attempted {
                Text(L.t("Stored memory unavailable for this chat"))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
        .onChange(of: scope) { _, _ in resetOwner() }
        .onChange(of: sceneID) { _, _ in resetOwner() }
        .onChange(of: selectionGeneration) { _, _ in resetOwner() }
        .onDisappear { resetOwner() }
    }

    /// - Input: current draft visit and actual selected chat/scene.
    /// - Output: exact owner receipt for the presented search control.
    /// - What: captures ownership before a stale button could choose a successor.
    /// - Dependencies: prepared bridge and existing passive delivery authority.
    private func currentSearchOwner(visit: UUID) -> PassiveRecordedFileJournalDeliveryAuthority? {
        let bridge = appState.databaseBridge
        guard let sceneID, let scope, let generation = bridge.db.startupReadReceipt else { return nil }
        return .init(sceneID: sceneID, requestID: visit, selectionGeneration: selectionGeneration,
                     scope: scope, generation: generation, bridgeIdentity: ObjectIdentifier(bridge))
    }

    /// - Input: literal text edited in the local search field.
    /// - Output: new draft and no pending previous search result.
    /// - What: edits never initiate a storage read.
    /// - Dependencies: exact draft visit and local reset.
    private func editSearch(_ value: String) {
        if searchDraft.setText(value) { reset() }
    }

    /// - Input: explicit search Button, current draft and its presented owner.
    /// - Output: one exact owner-bound manual search if still current.
    /// - What: refuses old draft/owner A→B→A or a second in-flight request.
    /// - Dependencies: existing delivery authority and draft visit.
    private func readSearch(_ query: PassiveStoredMemorySearchQuery, visit: UUID,
                            presentedOwner: PassiveRecordedFileJournalDeliveryAuthority?) {
        guard requestID == nil, searchDraft.accepts(query, presentedVisit: visit),
              let presentedOwner, presentedOwner.requestID == visit else { return }
        let bridge = appState.databaseBridge
        guard presentedOwner.matchesOwner(sceneID: sceneID, selectionGeneration: selectionGeneration,
                                          scope: scope, generation: bridge.db.startupReadReceipt,
                                          bridgeIdentity: ObjectIdentifier(bridge)) else { return }
        readMemory(search: query, searchVisit: visit)
    }

    /// - Input: explicit unfiltered read button invocation.
    /// - Output: newest stored records and a cleared search draft.
    /// - What: keeps the original latest-records action separate from search.
    /// - Dependencies: existing manual read path.
    private func readMemory() {
        searchDraft.invalidate()
        readMemory(search: nil, searchVisit: nil)
    }

    /// - Input: explicit current selected-chat read invocation and optional validated literal.
    /// - Output: one bounded stored preview owned by the exact current scene/visit.
    /// - What: no creation, mining, storage opening, context send, tool or task mutation.
    /// - Dependencies: prepared bridge generation and existing passive delivery authority.
    private func readMemory(search: PassiveStoredMemorySearchQuery?, searchVisit: UUID?) {
        reset()
        attempted = true
        let bridge = appState.databaseBridge
        guard let sceneID, let scope, let generation = bridge.db.startupReadReceipt else { return }
        let id = UUID()
        let authority = PassiveRecordedFileJournalDeliveryAuthority(sceneID: sceneID, requestID: id,
            selectionGeneration: selectionGeneration, scope: scope, generation: generation, bridgeIdentity: ObjectIdentifier(bridge))
        requestID = id
        readTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                try? bridge.db.readPassiveStoredProjectMemory(scope: scope, expectedGeneration: generation, search: search) // best-effort: failed read displays unavailable.
            }.value
            let pending = requestID
            guard !Task.isCancelled, pending == authority.requestID else { return }
            requestID = nil
            readTask = nil
            let currentBridge = appState.databaseBridge
            guard let result, result.scope == authority.scope, result.generation == authority.generation,
                  result.search == search,
                  authority.matchesOwner(sceneID: self.sceneID, selectionGeneration: self.selectionGeneration,
                      scope: self.scope, generation: currentBridge.db.startupReadReceipt,
                      bridgeIdentity: ObjectIdentifier(currentBridge)) else { return }
            if let search {
                guard let searchVisit, searchDraft.accepts(search, presentedVisit: searchVisit) else { return }
            }
            snapshot = result
            snapshotAuthority = authority
            snapshotSearchVisit = searchVisit
        }
    }

    /// - Input: departure/reselection or a new manual read.
    /// - Output: no retained old-view snapshot or result authority.
    /// - What: cancels local display only, never changes memory or context.
    /// - Dependencies: SwiftUI view-owned state.
    private func reset() {
        readTask?.cancel()
        readTask = nil
        requestID = nil
        snapshot = nil
        snapshotAuthority = nil
        snapshotSearchVisit = nil
        attempted = false
    }

    /// - Input: departure, hide or a changed owner.
    /// - Output: no retained search text or result from the earlier visit.
    /// - What: old controls cannot reactivate the earlier query.
    /// - Dependencies: local search draft and request reset.
    private func resetOwner() {
        searchDraft.invalidate()
        reset()
    }

    /// - Input: already validated selected snapshot.
    /// - Output: recorded categories, bounded contents, source/date fields and honest limitations.
    /// - What: no action link, no assertion these facts were used or independently verified.
    /// - Dependencies: bounded storage projection.
    private func memory(_ snapshot: PassiveStoredProjectMemory) -> some View {
        StoredProjectMemoryContent(rows: snapshot.rows, hasEarlierRecords: snapshot.hasEarlierRecords,
            hasOmittedInvalidSources: snapshot.hasOmittedInvalidSources, language: LocalizationRuntime.currentLanguage,
            palette: StoredProjectMemoryPalette(textPrimary: Color.mimo.textPrimary,
                textSecondary: Color.mimo.textSecondary, textMuted: Color.mimo.textMuted),
            isSearch: snapshot.search != nil)
    }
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
