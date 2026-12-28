import SwiftUI
import MyCoderCore
import MyCoderStorage

/// A request stays attached to its saved user row even after a model switch.
@MainActor
struct PointRequestButton: View {
    let snapshot: PointRequestSnapshot
    let message: Message
    let sessionID: String?
    let partsHydration: MessagePartsHydrationAction?
    let openSaved: @MainActor () -> Void
    @Environment(\.contextInterfaceLanguage) private var language
    @EnvironmentObject private var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var presented: PointInspectorOwner?

    var body: some View {
        let owner = PointInspectorOwner(app: appState, scene: sceneID, session: sessionID,
                                        snapshot: snapshot, message: message)
        Button {
            guard let owner else {
                if MessageContextDestination.hasSavedContext(message) { openSaved() }
                return
            }
            guard owner.isCurrent(appState, scene: sceneID) else { return }
            presented = owner
        } label: {
            Label(PointCopy.requestCard.localized(language), systemImage: "list.bullet.rectangle")
                .interfaceFont(size: 11, weight: .medium)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(Color.mimo.brand)
                .background(Color.mimo.brand.opacity(0.07), in: Capsule())
                .overlay(Capsule().stroke(Color.mimo.brand.opacity(0.33)))
        }
        .accessibilityIdentifier("point.request." + snapshot.requestID)
        .buttonStyle(.plain)
        .disabled(owner == nil && !MessageContextDestination.hasSavedContext(message))
        .sheet(item: $presented) { selected in
            PointRequestSheet(snapshot: snapshot, message: message, owner: selected,
                              partsHydration: partsHydration)
                .environmentObject(appState)
        }
    }
}

struct PointInspectorOwner: Identifiable, Equatable, Sendable {
    let id: UUID
    let scope: PointTaskScope
    let generation: DatabaseStartupReadReceipt
    let visit: WorkspaceSceneBackendVisit
    let selection: UUID
    let bridge: ObjectIdentifier
    let snapshot: PointRequestSnapshot
    var request: String { snapshot.requestID }

    @MainActor
    init?(app: AppState, scene: UUID?, session: String?, snapshot: PointRequestSnapshot, message: Message) {
        guard let scene, let session, let selected = app.selectedSession,
              session.utf8.elementsEqual(selected.id.utf8),
              let scope = PointTaskScope(sessionID: session,
                projectRoot: selected.directory, workspaceRoot: app.selectedWorkspace?.path),
              let generation = app.databaseBridge.db.startupReadReceipt,
              message.role == .user, message.sendInfo?.pointRequest == snapshot,
              snapshot.belongs(to: session, projectRoot: scope.capturedRoot,
                                                       userID: message.id, prompt: message.content) else { return nil }
        id = scene
        self.scope = scope
        self.generation = generation
        visit = app.workspaceSceneBackendVisit
        selection = app.presentation.projectlessBindingSelectionGeneration
        bridge = ObjectIdentifier(app.databaseBridge)
        self.snapshot = snapshot
    }

    /// - Input: current rendered workspace and scene.
    /// - Output: whether the exact visit may still present a result or add a user note.
    /// - What: reject another scene and session changes, including a return to the same chat.
    /// - Dependencies: scene, backend visit, database, project and selected session.
    @MainActor
    func isCurrent(_ app: AppState, scene: UUID?) -> Bool {
        id == scene && visit == app.workspaceSceneBackendVisit && selection == app.presentation.projectlessBindingSelectionGeneration
            && generation == app.databaseBridge.db.startupReadReceipt && bridge == ObjectIdentifier(app.databaseBridge)
            && scope == PointTaskScope(sessionID: app.selectedSession?.id,
                projectRoot: app.selectedSession?.directory, workspaceRoot: app.selectedWorkspace?.path)
    }

    /// - Input: request snapshot and the currently rendered user row.
    /// - Output: whether both still belong to the captured request.
    /// - What: refuse a reused row, replaced receipt or edited prompt.
    /// - Dependencies: typed send metadata and exact snapshot scope.
    func matches(_ presented: PointRequestSnapshot, message: Message) -> Bool {
        snapshot == presented && request.utf8.elementsEqual(presented.requestID.utf8)
            && snapshot.userID.utf8.elementsEqual(presented.userID.utf8)
            && snapshot.assistantID.utf8.elementsEqual(presented.assistantID.utf8)
            && message.role == .user && message.sendInfo?.pointRequest == presented
            && presented.belongs(to: scope.sessionID, projectRoot: scope.capturedRoot,
                                 userID: message.id, prompt: message.content)
    }
}

/// Captures the exact asynchronous passive read, including a scene-only change.
private struct PointSheetReadTicket: Equatable, Sendable {
    let owner: PointInspectorOwner
    let scene: UUID?
    let current: Bool
    let revision: UUID
}

/// Explicit offscreen-only test observation; the ordinary sheet keeps its own
/// appearance, page binding and read admission. No action is invoked by this fixture.
@MainActor
struct PointRequestSheetFixture {
    let language: AppLanguage
    let palette: RecordedFileJournalPalette
    let background: Color
    let present: @MainActor (PointInspectorOwner, PointCopy, PointTaskDetails, Binding<PointCopy>, CGSize) -> Void
    let unavailable: @MainActor (PointInspectorOwner) -> Void

    init(language: AppLanguage, palette: RecordedFileJournalPalette, background: Color,
         present: @escaping @MainActor (PointInspectorOwner, PointCopy, PointTaskDetails, Binding<PointCopy>, CGSize) -> Void,
         unavailable: @escaping @MainActor (PointInspectorOwner) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.language = language
        self.palette = palette
        self.background = background
        self.present = present
        self.unavailable = unavailable
    }
}

@MainActor
struct PointRequestSheet: View {
    let snapshot: PointRequestSnapshot
    let message: Message
    let owner: PointInspectorOwner
    let fixture: PointRequestSheetFixture?
    let partsHydration: MessagePartsHydrationAction?
    @Environment(\.contextInterfaceLanguage) private var interfaceLanguage
    @State private var showingPrompt = false
    @EnvironmentObject var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @Environment(\.dismiss) private var dismiss
    @State var page = PointCopy.input
    @State var details: PointTaskDetails?
    @State private var loading = true
    @State private var delivered: PointSheetReadTicket?
    @State private var revision = UUID()
    @State private var kind = PointTaskEvent.Kind.requirement
    @State private var reference: UUID?
    @State private var note = ""
    @State private var failed = false
    @State var focus: UUID?

    private let pages: [PointCopy] = [.input, .notes, .timeline, .verification, .record]
    private let choices: [PointTaskEvent.Kind] = [.requirement, .constraint, .decision, .observed,
                                                 .failed, .wait, .withdrawn]

    init(snapshot: PointRequestSnapshot, message: Message, owner: PointInspectorOwner,
         fixture: PointRequestSheetFixture? = nil, partsHydration: MessagePartsHydrationAction? = nil) {
        self.snapshot = snapshot
        self.message = message
        self.owner = owner
        self.fixture = fixture
        self.partsHydration = partsHydration
    }

    var language: AppLanguage { fixture?.language ?? interfaceLanguage }
    var palette: RecordedFileJournalPalette {
        fixture?.palette ?? .init(textPrimary: Color.mimo.textPrimary,
            textSecondary: Color.mimo.textSecondary, textMuted: Color.mimo.textMuted)
    }

    private var ticket: PointSheetReadTicket {
        .init(owner: owner, scene: sceneID, current: owner.isCurrent(appState, scene: sceneID)
            && owner.matches(snapshot, message: message), revision: revision)
    }

    var isDeliveredCurrent: Bool { ticket.current && delivered == ticket && !loading && details != nil }

    var body: some View {
        let expected = ticket
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(PointCopy.requestCard.localized(language), systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Spacer()
                if expected.current && MessageContextDestination.hasSavedContext(message) {
                    Button(ContextInterfaceCopy.promptTitle(hasPrompt: MessageContextDestination.hasPrompt(message), language: language)) {
                        guard ticket.current else { return }
                        partsHydration?.run(message.id)
                        showingPrompt = true
                    }
                    .accessibilityIdentifier("point.compiledPrompt")
                }
                Button(LocalizationRuntime.t("Close", language: language)) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !expected.current {
                unavailable
            } else if loading || delivered != expected {
                ProgressView().controlSize(.small)
            } else if let details {
                Picker(PointCopy.data.localized(language), selection: $page) {
                    ForEach(pages, id: \.self) { section in Text(section.localized(language)).tag(section) }
                }.pickerStyle(.segmented).labelsHidden()
                Divider()
                if page == .record {
                    editor
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            measuredContents(details)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 8)
                        }
                        .onChange(of: focus) { _, new in
                            if let new { proxy.scrollTo(new, anchor: .top) }
                        }
                    }
                }
            } else {
                unavailable
            }
        }
        .padding(20)
        .frame(minWidth: 630, idealWidth: 720, maxWidth: 900, minHeight: 430, idealHeight: 560, maxHeight: 760)
        .foregroundColor(palette.textPrimary)
        .background(fixture?.background ?? Color.mimo.background)
        .sheet(isPresented: $showingPrompt) {
            if ticket.current {
                let content = MessageContextSheetLogic.content(for: message)
                CompiledContextSheet(text: content.text, fallback: content.fallback)
                    .environment(\.contextInterfaceLanguage, language)
            } else {
                unavailable
            }
        }
        .onChange(of: expected.current) { _, current in if !current { showingPrompt = false } }
        .onChange(of: sceneID) { _, _ in retireDelivery() }
        .onDisappear { retireDelivery() }
        .task(id: expected) { await reload(expected) }
    }

    private var unavailable: some View {
        Text(PointCopy.unknown.localized(language)).foregroundStyle(.secondary)
            .onAppear { fixture?.unavailable(owner) }
    }

    /// - Input: delivered owner-bound details already used by the visible page.
    /// - Output: production content, with optional offscreen layout observation.
    /// - What: fixture captures the real picker binding only after native layout.
    /// - Dependencies: SwiftUI geometry and explicit test fixture.
    @ViewBuilder private func measuredContents(_ details: PointTaskDetails) -> some View {
        if let fixture {
            let displayed = page
            contents.onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fixture.present(owner, displayed, details, $page, size)
            }
            .id(displayed)
        } else {
            contents
        }
    }

    @ViewBuilder private var contents: some View {
        switch page {
        case .notes: memory
        case .timeline: timeline
        case .verification: review
        default: overview
        }
    }

    private var targets: [PointTaskEvent] {
        let events = details?.events ?? []
        let retired = Set(events.filter { $0.kind == .withdrawn }.compactMap(\.reference))
        return events.filter {
            !retired.contains($0.id) && ($0.kind == .requirement ||
                (kind == .withdrawn && ($0.kind == .constraint || $0.kind == .decision)))
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(PointCopy.retained.localized(language)).foregroundColor(palette.textSecondary)
            Picker(PointCopy.record.localized(language), selection: $kind) {
                ForEach(choices, id: \.self) { choice in
                    Text(PointCopy.event(choice, language: language)).tag(choice)
                }
            }
            .onChange(of: kind) { _, _ in reference = nil }
            if needsTarget {
                Picker(PointCopy.requirement.localized(language), selection: $reference) {
                    Text("—").tag(nil as UUID?)
                    ForEach(targets) { item in
                        Text(verbatim: item.detail).tag(Optional(item.id))
                    }
                }
            }
            TextField(PointCopy.details.localized(language), text: $note)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("point.note")
            Text(PointCopy.hint.localized(language)).font(.caption).foregroundStyle(.secondary)
            if failed { Text(PointCopy.issue.localized(language)).foregroundColor(.red) }
            HStack {
                Spacer()
                Button(PointCopy.save.localized(language)) { saveNote() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            Spacer()
        }
    }

    private var needsTarget: Bool { kind.isReview || kind == .withdrawn }

    private var canSave: Bool {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return isDeliveredCurrent && !text.isEmpty && text.count <= 320
            && PointTaskEvent.excerpt(text) == text && (!needsTarget || targets.contains { $0.id == reference })
    }

    /// - Input: the exact displayed request and note.
    /// - Output: one user-authored observation or a visible error.
    /// - What: recording is a separate, explicit action outside the read-only review.
    /// - Dependencies: current owner and task database.
    private func saveNote() {
        guard canSave else { return }
        do {
            try appState.databaseBridge.db.addPointNote(scope: owner.scope, generation: owner.generation,
                requestID: owner.request, kind: kind, detail: note, reference: needsTarget ? reference : nil)
            failed = false
            note = ""
            reference = nil
            page = kind.isReview ? .verification : .notes
            loading = true
            revision = UUID()
        } catch {
            failed = true
        }
    }

    /// - Input: scene transition or sheet disappearance.
    /// - Output: no cached displayed receipt remains eligible on a return visit.
    /// - What: retire only local passive read state; the chat and database are untouched.
    /// - Dependencies: the sheet-local read revision.
    private func retireDelivery() {
        details = nil
        delivered = nil
        loading = true
        revision = UUID()
    }

    /// - Input: read-only request key, scene visit and database receipt.
    /// - Output: current details only.
    /// - What: loading a card cannot change a task, invoke tools or perform a review.
    /// - Dependencies: local SQLite.
    private func reload(_ expected: PointSheetReadTicket) async {
        guard !Task.isCancelled, expected == ticket else { return }
        details = nil
        delivered = nil
        loading = expected.current
        guard expected.current else { return }
        let db = appState.databaseBridge.db
        let scope = owner.scope
        let generation = owner.generation
        let captured = snapshot
        let result = await Task.detached(priority: .userInitiated) {
            AppLog.attempt("Read task observations") {
                try db.pointTaskDetails(scope: scope, generation: generation, snapshot: captured)
            }
        }.value
        guard !Task.isCancelled, expected == ticket, expected.current else { return }
        details = result ?? nil
        delivered = expected
        loading = false
    }
}
