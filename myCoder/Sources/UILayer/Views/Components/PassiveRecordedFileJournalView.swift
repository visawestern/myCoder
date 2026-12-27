import SwiftUI
import MyCoderStorage
import MyCoderServices

/// Explicit local journal read for the currently selected project/chat only.
/// No automatic query, new connection, file action, or persistent UI setting.
@MainActor
package struct PassiveRecordedFileJournalView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var snapshot: PassiveRecordedFileJournal?
    @State private var chronology: PassiveRecordedChronology?
    @State private var snapshotAuthority: PassiveRecordedFileJournalDeliveryAuthority?
    @State private var snapshotBackendVisit: WorkspaceSceneBackendVisit?
    @State private var requestID: UUID?
    @State private var readTask: Task<Void, Never>?
    @State private var attempted = false
    @State private var readVisit = PassiveRecordedFileJournalReadVisit()
    private let fixture: PassiveRecordedEvidenceFixture?

    package init(fixture: PassiveRecordedEvidenceFixture? = nil) { self.fixture = fixture }

    private var scope: PassiveRecordedFileJournalScope? {
        .init(sessionID: appState.selectedSession?.id,
              projectRoot: appState.selectedSession?.directory,
              workspaceRoot: appState.selectedWorkspace?.path)
    }

    private var selectionGeneration: UUID { appState.presentation.projectlessBindingSelectionGeneration }

    private var currentSnapshot: PassiveRecordedFileJournal? {
        let bridge = appState.databaseBridge
        guard let snapshot, let authority = snapshotAuthority,
              snapshotBackendVisit == appState.workspaceSceneBackendVisit,
              authority.matchesOwner(sceneID: sceneID, selectionGeneration: selectionGeneration,
                                     scope: scope, generation: bridge.db.startupReadReceipt,
                                     bridgeIdentity: ObjectIdentifier(bridge)),
              snapshot.scope == authority.scope, snapshot.generation == authority.generation else { return nil }
        return snapshot
    }

    package var body: some View {
        let presented = readControlReceipt(bridge: appState.databaseBridge)
        return VStack(alignment: .leading, spacing: 4) {
            PassiveRecordedFileJournalReadButton(title: fixture?.label("Read recorded file journal") ?? L.t("Read recorded file journal"),
                presented: presented, pending: requestID != nil, onRead: readJournal)
                .modifier(PassiveRecordedEvidenceButtonStyle(fixture: fixture, control: .journal, visit: presented?.authority.requestID, enabled: presented != nil && requestID == nil))
                .interfaceFont(size: 10, weight: .semibold)
            if requestID != nil {
                Text(fixture?.label("Loading…") ?? L.t("Loading…")).interfaceFont(size: 10)
            } else if let snapshot = currentSnapshot {
                journal(snapshot)
            } else if attempted {
                Text(fixture?.label("Recorded file journal unavailable for this chat") ?? L.t("Recorded file journal unavailable for this chat"))
                    .interfaceFont(size: 10)
                    .foregroundColor(fixture?.filePalette.textMuted ?? Color.mimo.textMuted)
            }
        }
        .onChange(of: scope) { _, _ in reset() }
        .onChange(of: sceneID) { _, _ in reset() }
        .onChange(of: selectionGeneration) { _, _ in reset() }
        .onChange(of: appState.workspaceSceneBackendVisit) { _, _ in reset() }
        .onDisappear { reset() }
    }

    /// - Input: the current prepared bridge and mounted view.
    /// - Output: exact receipt of the owner represented by a rendered read button.
    /// - What: captures the selected visit before an asynchronous or retained control can fire.
    /// - Dependencies: local visit and existing delivery authority.
    private func readControlReceipt(bridge: DatabaseBridge) -> PassiveRecordedFileJournalReadReceipt? {
        readVisit.receipt(sceneID: sceneID, selectionGeneration: selectionGeneration,
            backendVisit: appState.workspaceSceneBackendVisit, scope: scope,
            generation: bridge.db.startupReadReceipt, bridgeIdentity: ObjectIdentifier(bridge))
    }

    /// - Input: explicit read button's captured receipt, not the successor's selection.
    /// - Output: one bounded local metadata snapshot, only while owner remains current.
    /// - What: refuse stale controls before clearing state, reading or capturing route metadata.
    /// - Dependencies: current prepared bridge and one-use local visit.
    private func readJournal(_ presented: PassiveRecordedFileJournalReadReceipt) {
        let bridge = appState.databaseBridge
        let current = readControlReceipt(bridge: bridge)
        guard readVisit.consume(presented, current: current, hasPendingRead: requestID != nil) else { return }
        resetReadState()
        attempted = true
        let id = UUID()
        let admitted = PassiveRecordedFileJournalPendingRead(presented: presented, requestID: id)
        let authority = admitted.authority
        // Capture only projected role/time/outcome metadata already supplied
        // to this selected chat's route panel. The SQLite read is independent.
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(
            sessionID: authority.scope.sessionID, entries: appState.modelRouteJournal)
        requestID = id
        readTask = Task { @MainActor in
            defer {
                if requestID == id {
                    requestID = nil
                    readTask = nil
                }
            }
            let result = await admitted.readIfCurrent(bridge: bridge) {
                (readControlReceipt(bridge: appState.databaseBridge), requestID)
            }
            // Recheck the actual publication boundary as well; an admitted
            // SQLite read can complete after changing the selected visit.
            guard !Task.isCancelled, let result,
                  admitted.accepts(result, current: readControlReceipt(bridge: appState.databaseBridge),
                                   pendingRequestID: requestID) else { return }
            snapshot = result
            chronology = PassiveRecordedChronology(journal: result, routes: routes)
            snapshotAuthority = authority
            snapshotBackendVisit = admitted.backendVisit
        }
    }

    /// - Input: selected scope changing or disappearance.
    /// - Output: no stale rendered control, snapshot or pending read authority.
    /// - What: even a later identical scope must use a new manual read Button.
    /// - Dependencies: current view-owned visit and state.
    private func reset() {
        readVisit.invalidate()
        resetReadState()
    }

    /// - Input: an invalidated owner or newly consumed read control.
    /// - Output: no old local snapshot/task.
    /// - What: cancel only this view's display; never mutate stored facts.
    /// - Dependencies: current view-owned state.
    private func resetReadState() {
        readTask?.cancel()
        readTask = nil
        requestID = nil
        snapshot = nil
        chronology = nil
        snapshotAuthority = nil
        snapshotBackendVisit = nil
        attempted = false
    }

    /// - Input: exact current read-only selected journal snapshot.
    /// - Output: factual recorded operation lines with explicit evidence limitations.
    /// - What: no clickable path, executor/revision/publish claims or snapshot content.
    /// - Dependencies: already projected bounded rows and existing scene appearance.
    @ViewBuilder
    private func journal(_ snapshot: PassiveRecordedFileJournal) -> some View {
        let language = fixture?.language ?? LocalizationRuntime.currentLanguage
        let palette = fixture?.filePalette ?? RecordedFileJournalPalette(textPrimary: Color.mimo.textPrimary,
            textSecondary: Color.mimo.textSecondary, textMuted: Color.mimo.textMuted)
        if let visit = snapshotAuthority?.requestID, !appState.serverConnected,
           PassiveRecordedFileRevision.canCompare(snapshot) {
            PassiveRecordedRevisionControl(journal: snapshot, labels: PassiveRecordedFileLabels(language),
                                           palette: palette) {
                !appState.serverConnected && snapshotAuthority?.requestID == visit && currentSnapshot == snapshot
            }
            .id(visit)
        }
        RecordedFileJournalContent(rows: snapshot.rows, hasEarlierRecords: snapshot.hasEarlierRecords,
            hasOmittedPaths: snapshot.hasOmittedPaths, language: language, palette: palette)
            .onAppear { fixture?.presentFiles(snapshot, true) }
            .onDisappear { fixture?.presentFiles(snapshot, false) }
        if let chronology {
            DisclosureGroup {
                RecordedChronologyContent(chronology: chronology, language: language, palette: palette)
                    .onAppear { fixture?.presentChronology(chronology, true) }
                    .onDisappear { fixture?.presentChronology(chronology, false) }
            } label: {
                Text(verbatim: LocalizationRuntime.t("Recorded chronology", language: language))
                    .interfaceFont(size: 10, weight: .semibold)
            }
            .modifier(PassiveRecordedEvidenceDisclosureStyle(fixture: fixture, visit: snapshotAuthority?.requestID))
        }
    }
}

/// Exact read-only selection receipt. The backend epoch also rejects coalesced
/// same-ID directory/project ABA before any SwiftUI owner-reset callback.
package struct PassiveRecordedFileJournalReadReceipt: Equatable, Sendable {
    package let authority: PassiveRecordedFileJournalDeliveryAuthority
    package let backendVisit: WorkspaceSceneBackendVisit
}

/// The admitted local query retains its original backend/bridge and actual
/// pending request, not the one-use rendered control nonce after consumption.
package struct PassiveRecordedFileJournalPendingRead: Sendable {
    package let authority: PassiveRecordedFileJournalDeliveryAuthority
    package let backendVisit: WorkspaceSceneBackendVisit

    package init(presented: PassiveRecordedFileJournalReadReceipt, requestID: UUID) {
        let offered = presented.authority
        authority = .init(sceneID: offered.sceneID, requestID: requestID,
            selectionGeneration: offered.selectionGeneration, scope: offered.scope,
            generation: offered.generation, bridgeIdentity: offered.bridgeIdentity)
        backendVisit = presented.backendVisit
    }

    /// - Input: newly sampled rendered owner and active request UUID.
    /// - Output: true only for the still-current captured query owner.
    /// - What: the rotated rendered-button nonce is intentionally independent of the admitted request.
    /// - Dependencies: exact byte scope, scene/selection, backend visit and prepared database generation.
    package func isCurrent(at current: PassiveRecordedFileJournalReadReceipt?, pendingRequestID: UUID?) -> Bool {
        guard let current, pendingRequestID == authority.requestID,
              backendVisit == current.backendVisit else { return false }
        let owner = current.authority
        return authority.matchesOwner(sceneID: owner.sceneID, selectionGeneration: owner.selectionGeneration,
            scope: owner.scope, generation: owner.generation, bridgeIdentity: owner.bridgeIdentity)
    }

    /// - Input: existing exact read and a fresh main-actor owner snapshot immediately before dispatch.
    /// - Output: bounded originally admitted journal snapshot, or nil before any SQL if stale/cancelled.
    /// - What: a queued cancelled/old owner task cannot launch detached work. Once dispatched,
    ///   the existing read remains scoped to the original owner and must pass the separate publication gate.
    /// - Dependencies: captured bridge identity, current owner/request and existing prepared metadata read.
    @MainActor
    package func readIfCurrent(bridge: DatabaseBridge,
                                current: @MainActor () -> (PassiveRecordedFileJournalReadReceipt?, UUID?))
        async -> PassiveRecordedFileJournal? {
        let (receipt, pendingID) = current()
        guard !Task.isCancelled, ObjectIdentifier(bridge) == authority.bridgeIdentity,
              isCurrent(at: receipt, pendingRequestID: pendingID) else { return nil }
        let scope = authority.scope, generation = authority.generation
        return await Task.detached(priority: .userInitiated) {
            try? bridge.db.readPassiveRecordedFileJournal(scope: scope, expectedGeneration: generation) // best-effort: failed read displays unavailable, not empty.
        }.value
    }

    /// - Input: actual bounded result and present owner/request at delivery.
    /// - Output: exact publication authorization, not permission to run actions.
    /// - What: rejects changed selection, backend, generation and superseded request after a valid read.
    /// - Dependencies: isCurrent and original result scope/generation.
    package func accepts(_ snapshot: PassiveRecordedFileJournal, current: PassiveRecordedFileJournalReadReceipt?,
                         pendingRequestID: UUID?) -> Bool {
        isCurrent(at: current, pendingRequestID: pendingRequestID)
            && snapshot.scope == authority.scope && snapshot.generation == authority.generation
    }
}

/// One local rendered-button visit, separate from an admitted query's request ID.
package struct PassiveRecordedFileJournalReadVisit {
    package private(set) var id = UUID()

    package init() {}

    /// - Input: exact current scene, selected owner and prepared bridge.
    /// - Output: immutable receipt for this presentation, or nil without a known owner.
    /// - What: a button without authority cannot start a saved-journal read.
    /// - Dependencies: current local visit and existing delivery authority.
    package func receipt(sceneID: UUID?, selectionGeneration: UUID, backendVisit: WorkspaceSceneBackendVisit,
                         scope: PassiveRecordedFileJournalScope?, generation: DatabaseStartupReadReceipt?,
                         bridgeIdentity: ObjectIdentifier) -> PassiveRecordedFileJournalReadReceipt? {
        guard let sceneID, let scope, let generation else { return nil }
        let authority = PassiveRecordedFileJournalDeliveryAuthority(sceneID: sceneID, requestID: id,
            selectionGeneration: selectionGeneration, scope: scope, generation: generation, bridgeIdentity: bridgeIdentity)
        return .init(authority: authority, backendVisit: backendVisit)
    }

    /// - Input: receipt captured by the displayed control and freshly sampled same-owner receipt.
    /// - Output: one-use admission iff both represent this exact current visit.
    /// - What: reject a stale or pending read before any underlying query can begin.
    /// - Dependencies: byte-exact owner, scene/bridge identity and UUID.
    package mutating func consume(_ presented: PassiveRecordedFileJournalReadReceipt,
                                  current: PassiveRecordedFileJournalReadReceipt?,
                                  hasPendingRead: Bool) -> Bool {
        guard !hasPendingRead, presented.authority.requestID == id,
              let current, current == presented else { return false }
        invalidate()
        return true
    }

    /// - Input: one selection/display retirement or consumed control.
    /// - Output: a new local Button visit, not a changed active selection.
    /// - What: previous same-scope controls cannot become current again.
    /// - Dependencies: UUID.
    package mutating func invalidate() { id = UUID() }
}

/// Actual manual journal Button with immutable presented ownership.
@MainActor
package struct PassiveRecordedFileJournalReadButton: View {
    private let title: String
    private let presented: PassiveRecordedFileJournalReadReceipt?
    private let pending: Bool
    private let onRead: @MainActor (PassiveRecordedFileJournalReadReceipt) -> Void

    package init(title: String, presented: PassiveRecordedFileJournalReadReceipt?, pending: Bool,
                 onRead: @escaping @MainActor (PassiveRecordedFileJournalReadReceipt) -> Void) {
        self.title = title
        self.presented = presented
        self.pending = pending
        self.onRead = onRead
    }

    package var body: some View {
        Button {
            guard !pending, let presented else { return }
            onRead(presented)
        } label: {
            Text(verbatim: title)
        }
        .disabled(pending || presented == nil)
        .id(presented?.authority.requestID)
    }
}

/// Explicit appearance, so the actual content can mount without AppState or
/// accessing global theme settings.
package struct RecordedFileJournalPalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
    }
}

/// Exact localized labels of an already projected record; no inferred actor,
/// extra data lookup or mutation of the app's language setting.
package struct RecordedFileJournalRowLabels: Equatable {
    package let operation: String
    package let path: String
    package let time: String
    package let undoFlag: String
    package let message: String
    package let sourceRole: String
    package let sourceTime: String

    package init(row: PassiveRecordedFileJournal.Row, language: AppLanguage) {
        let key: String
        switch row.operation {
        case .write: key = "Recorded file write"
        case .append: key = "Recorded file append"
        case .edit: key = "Recorded file edit"
        }
        let unknown = LocalizationRuntime.t(AppLocalizationKey.locSkillCatalogNotRecorded.rawValue, language: language)
        operation = LocalizationRuntime.t(key, language: language)
        path = row.displayPath
        time = LocalizationRuntime.t("Journal entry created (UTC)", language: language) + ": " + (row.recordedUTC ?? unknown)
        let flag = row.storedUndoFlag.map { value in
            LocalizationRuntime.t(value ? "1 (set)" : "0 (not set)", language: language)
        } ?? unknown
        undoFlag = LocalizationRuntime.t("Stored undo flag at read (not current availability, permission or result)", language: language)
            + ": " + flag
        message = LocalizationRuntime.t("Recorded same-chat message ID", language: language) + ": " + (row.messageID ?? unknown)
        let role: String
        switch row.sourceRole {
        case .user: role = LocalizationRuntime.t("User message", language: language)
        case .assistant: role = LocalizationRuntime.t("Assistant message", language: language)
        case .system: role = LocalizationRuntime.t("System message", language: language)
        case nil: role = unknown
        }
        sourceRole = LocalizationRuntime.t("Existing stored source message role", language: language) + ": " + role
        sourceTime = LocalizationRuntime.t("Existing stored source message time (UTC)", language: language)
            + ": " + (row.sourceMessageUTC ?? unknown)
    }
}

/// Actual passive metadata rendering of the journal. This leaf has no app
/// state, database, filesystem, navigation or action dependency.
package struct RecordedFileJournalContent: View {
    package let rows: [PassiveRecordedFileJournal.Row]
    package let hasEarlierRecords: Bool
    package let hasOmittedPaths: Bool
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: LocalizationRuntime.t(
                "Recorded operations are not proof of the current file, actor, commit or publication.", language: language))
                .interfaceFont(size: 9)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text(verbatim: LocalizationRuntime.t("No visible recorded file operations", language: language))
                    .interfaceFont(size: 10)
                    .foregroundColor(palette.textMuted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { row in
                            RecordedFileJournalRow(row: row, language: language, palette: palette)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            if hasEarlierRecords {
                Text(verbatim: LocalizationRuntime.t("Only latest 50 recorded file operations are shown", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
            if hasOmittedPaths {
                Text(verbatim: LocalizationRuntime.t("Some recorded paths are unavailable or outside this project", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
        }
    }
}

package struct RecordedFileJournalRow: View {
    package let row: PassiveRecordedFileJournal.Row
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        let labels = RecordedFileJournalRowLabels(row: row, language: language)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: labels.operation + " · " + PassiveRecordedFileLabels(language).caption(row))
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: labels.path)
                .foregroundColor(palette.textPrimary)
                .lineLimit(2)
                .help(Text(verbatim: labels.path))
            Text(verbatim: labels.time)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: labels.undoFlag)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: labels.message)
                .foregroundColor(palette.textMuted)
                .lineLimit(1)
            Text(verbatim: labels.sourceRole)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: labels.sourceTime)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .interfaceFont(size: 9)
    }
}
