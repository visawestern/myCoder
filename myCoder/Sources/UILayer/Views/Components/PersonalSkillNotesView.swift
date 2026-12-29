import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Observes the actual settings controls without injecting OS events.
@MainActor
struct PersonalSkillNotesFixture {
    let control: @MainActor (PersonalSkillNoteControl, PrimitiveButtonStyleConfiguration) -> Void
    let editor: @MainActor (Binding<String>, Binding<String>) -> Void
    let deletionAdmitted: @MainActor () -> Void

    init(control: @escaping @MainActor (PersonalSkillNoteControl, PrimitiveButtonStyleConfiguration) -> Void,
         editor: @escaping @MainActor (Binding<String>, Binding<String>) -> Void,
         deletionAdmitted: @escaping @MainActor () -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.control = control
        self.editor = editor
        self.deletionAdmitted = deletionAdmitted
    }
}

enum PersonalSkillNoteControl: Hashable {
    case create, open(Int64), save, close, askDelete, cancelDelete, confirmDelete
}

/// A local notebook, not a source of installed skills or model context.
@MainActor
struct PersonalSkillNotesView: View {
    let database: DatabaseManager
    private let language: AppLanguage
    private let fixture: PersonalSkillNotesFixture?
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var before: Int64?
    @State private var back: [Int64?] = []
    @State private var page: PersonalSkillNotePage?
    @State private var generation: DatabaseStartupReadReceipt?
    @State private var editing = false
    @State private var target: PersonalSkillNoteSummary?
    @State private var editorGeneration: DatabaseStartupReadReceipt?
    @State private var origin: PersonalSkillNoteOrigin?
    @State private var title = ""
    @State private var bodyText = ""
    @State private var confirmationVisit: UUID?
    @State private var busy = false
    @State private var error: PersonalSkillNoteError?
    @State private var token = UUID()
    @State private var task: Task<Void, Never>?

    init(database: DatabaseManager, language: AppLanguage, fixture: PersonalSkillNotesFixture? = nil) {
        self.database = database
        self.language = language
        self.fixture = fixture
    }

    private var labels: PersonalSkillNotesLabels { .localized(language) }
    private var readyPage: PersonalSkillNotePage? {
        guard generation != nil, generation == database.startupReadReceipt,
              submittedQuery.utf8.elementsEqual(query.utf8) else { return nil }
        return page
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: labels.description).foregroundStyle(.secondary)
            if editing {
                if let confirmationVisit, let target { removalControls(target, visit: confirmationVisit) }
                else { editor }
            } else {
                controls
                if let readyPage { results(readyPage) }
            }
            if busy { ProgressView().controlSize(.small) }
            if let error {
                Text(verbatim: error == .staleRecord ? labels.stale : label(.locSkillCatalogReferenceUnavailable))
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { search() }
        .onDisappear {
            task?.cancel()
            task = nil
            token = UUID()
            page = nil
            busy = false
            clearEditor()
        }
    }

    /// - Input: the actual local text binding.
    /// - Output: production design style or the fixture's native neutral border.
    /// - What: isolated fixtures never read the process-global user theme.
    /// - Dependencies: existing TextField binding and explicit test fixture.
    @ViewBuilder private func styledField<V: View>(_ field: V) -> some View {
        if fixture == nil { field.zcodeTextFieldStyle() }
        else { field.textFieldStyle(.roundedBorder) }
    }

    private var controls: some View {
        HStack {
            styledField(TextField(label(.locSearch), text: $query))
                .onSubmit(search)
            Button(label(.locSearch), action: search)
            observed(Button(label(.locAdd)) {
                guard let receipt = database.startupReadReceipt else {
                    error = .unavailable
                    return
                }
                startEditing(nil, receipt: receipt)
            }, .create)
        }
        .controlSize(.small)
        .disabled(busy)
    }

    /// - Input: current metadata page only, no attached personal or reference text.
    /// - Output: one lazy page of selectable titles and explicit navigation controls.
    /// - What: rows perform no reads until selected; paging releases the former page.
    /// - Dependencies: PersonalSkillNotePage.
    private func results(_ page: PersonalSkillNotePage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if page.summaries.isEmpty {
                Text(verbatim: label(.locSkillCatalogNoMatches)).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(label(.locSkillCatalogPreviousPage)) { goBack() }.disabled(back.isEmpty)
                    Spacer()
                    Button(label(.locSkillCatalogNextPage)) {
                        guard let next = page.nextBeforeID else { return }
                        back.append(before)
                        load(before: next)
                    }.disabled(page.nextBeforeID == nil)
                }
                .controlSize(.small)
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(page.summaries) { row in
                        observed(Button { open(row) } label: {
                            HStack {
                                Text(verbatim: row.title).lineLimit(2)
                                Spacer()
                                Text(verbatim: label(.locEdit)).foregroundStyle(.secondary)
                            }
                        }, .open(row.id), plain: true)
                    }
                }
            }
        }.disabled(busy)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            styledField(TextField(label(.locTitle), text: $title))
            Text(verbatim: label(.locNote)).foregroundStyle(.secondary)
            TextEditor(text: $bodyText).frame(minHeight: 130)
                .accessibilityLabel(Text(verbatim: label(.locNote)))
            if let origin { originDetails(origin) }
            HStack {
                if let target {
                    observed(Button(label(.locDelete), role: .destructive) { beginRemoval(target) }, .askDelete)
                }
                Spacer()
                observed(Button(label(.locCancel)) { clearEditor() }, .close)
                observed(Button(label(.locSave)) { save() }, .save)
                    .disabled(PersonalSkillNoteInput(title: title, text: bodyText) == nil)
            }.controlSize(.small)
        }.disabled(busy)
            .onAppear { fixture?.editor($title, $bodyText) }
    }

    /// - Input: an explicit delete request from the currently selected editor.
    /// - Output: one new confirmation visit, never reusing an abandoned consent.
    /// - What: only opens the localized confirmation controls.
    /// - Dependencies: exact personal row selection and view state.
    private func beginRemoval(_ selected: PersonalSkillNoteSummary) {
        guard editing, target == selected, confirmationVisit == nil else { return }
        confirmationVisit = UUID()
    }

    /// - Input: one already active editor requesting deletion.
    /// - Output: explicit confirm or cancel controls in the same panel.
    /// - What: shows the exact personal row title; no deletion happens on presentation.
    /// - Dependencies: immutable selected personal ID and revision.
    private func removalControls(_ selected: PersonalSkillNoteSummary, visit: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: labels.remove).fontWeight(.semibold)
            Text(verbatim: selected.title)
            HStack {
                observed(Button(label(.locCancel), role: .cancel) {
                    if confirmationVisit == visit { confirmationVisit = nil }
                }, .cancelDelete)
                observed(Button(label(.locDelete), role: .destructive) { remove(selected, visit: visit) }, .confirmDelete)
            }.controlSize(.small)
        }
    }

    /// - Input: a real control and its fixture-only observation identifier.
    /// - Output: unchanged production button, or the native control configuration for a test.
    /// - What: receives no external input and never activates the button automatically.
    /// - Dependencies: PrimitiveButtonStyle and the isolated observer.
    @ViewBuilder private func observed<B: View>(_ button: B, _ control: PersonalSkillNoteControl,
                                                plain: Bool = false) -> some View {
        if let fixture {
            button.buttonStyle(PersonalSkillNotesCaptureStyle(control: control, observe: fixture.control))
        } else if plain {
            button.buttonStyle(.plain)
        } else {
            button
        }
    }

    /// - Input: immutable origin stored separately from the editable personal copy.
    /// - Output: literal license/notice, exact edition and digest, independent of changed note text.
    /// - What: never reopens a source path or implies that the edited note was reviewed.
    /// - Dependencies: PersonalSkillNoteOrigin and selected display language.
    private func originDetails(_ origin: PersonalSkillNoteOrigin) -> some View {
        let index = SkillCatalogIndexLabels.localized(language)
        return DisclosureGroup(label(.locSkillCatalogSource)) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: origin.guideID + " · " + origin.versionLabel)
                Text(verbatim: origin.sourceOrigin + " · " + origin.sourceLocator)
                Text(verbatim: index.sourceRevision + ": " + origin.sourceRevision)
                Text(verbatim: origin.originalSHA256).font(.system(.caption, design: .monospaced))
                if let author = origin.authorDeclared {
                    Text(verbatim: label(.locSkillCatalogDeclaredAuthor) + ": " + author)
                }
                Text(verbatim: index.license + ": " + origin.licenseID)
                Text(verbatim: origin.licenseNotice)
                ForEach(origin.legalArtifacts, id: \.id) { artifact in
                    Text(verbatim: artifact.licenseID + " · " + artifact.id)
                    Text(verbatim: artifact.sourceRepo + " · " + artifact.sourcePath)
                    Text(verbatim: artifact.sourceCommit + " · " + artifact.sourceBlob)
                    Text(verbatim: artifact.sha256).font(.system(.caption, design: .monospaced))
                    Text(verbatim: artifact.text)
                }
            }.foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    /// - Input: current text field and explicit search/return action.
    /// - Output: first metadata page of this exact, submitted query.
    /// - What: new terms revoke old cursors before reading the DB.
    /// - Dependencies: bound personal search.
    private func search() {
        guard !busy, !editing else { return }
        submittedQuery = query
        back.removeAll()
        load(before: nil)
    }

    /// - Input: one recorded keyset boundary.
    /// - Output: a new page for the current submitted query.
    /// - What: drops prior rows without ever disclosing their text.
    /// - Dependencies: generation-bound personal list.
    private func load(before cursor: Int64?) {
        before = cursor
        page = nil
        let suppliedQuery = submittedQuery
        run { db, receipt in
            try db.listPersonalSkillNotes(query: suppliedQuery, beforeID: cursor, expectedGeneration: receipt)
        } then: { result, receipt in
            page = result
            generation = receipt
        }
    }

    /// - Input: one previously visited boundary.
    /// - Output: a bounded preceding metadata page.
    /// - What: retains only scalar cursors.
    /// - Dependencies: local browse state.
    private func goBack() {
        guard !busy, !back.isEmpty else { return }
        load(before: back.removeLast())
    }

    /// - Input: a row still present in the current page.
    /// - Output: at most its exact personal body in the literal text editor.
    /// - What: stale revision, cancelled view and changed generation cannot open other text.
    /// - Dependencies: selected summary and personal body reader.
    private func open(_ row: PersonalSkillNoteSummary) {
        guard !editing, let generation, readyPage?.summaries.contains(row) == true else { return }
        run(requiring: generation) { db, receipt in
            try db.readPersonalSkillNote(row, expectedGeneration: receipt)
        } then: { note, receipt in startEditing(note, receipt: receipt) }
    }

    /// - Input: exact disclosed note or explicit New action.
    /// - Output: one local editor buffer.
    /// - What: editing alone never persists or activates anything.
    /// - Dependencies: personal note receipt.
    private func startEditing(_ note: PersonalSkillNote?, receipt: DatabaseStartupReadReceipt) {
        editorGeneration = receipt
        target = note?.summary
        origin = note?.origin
        title = note?.summary.title ?? ""
        bodyText = note?.text ?? ""
        editing = true
        error = nil
    }

    /// - Input: Close, Cancel or a successful explicit mutation.
    /// - Output: personal draft and body are released.
    /// - What: does not modify the database.
    /// - Dependencies: local view state.
    private func clearEditor() {
        editing = false
        target = nil
        origin = nil
        editorGeneration = nil
        title = ""
        bodyText = ""
        confirmationVisit = nil
        error = nil
    }

    /// - Input: the user's validated draft and current exact selection.
    /// - Output: refresh only after the write commits.
    /// - What: preserves editable text after a failed/stale save.
    /// - Dependencies: read-write guard and personal save.
    private func save() {
        guard editing, let editorGeneration,
              let input = PersonalSkillNoteInput(title: title, text: bodyText) else { return }
        let selected = target
        run(requiring: editorGeneration) { db, receipt in
            try db.savePersonalSkillNote(input, replacing: selected, expectedGeneration: receipt)
        } then: { _, _ in
            clearEditor()
            search()
        }
    }

    /// - Input: confirmation of the exact currently selected personal row.
    /// - Output: refresh only after its guarded deletion commits.
    /// - What: cancellation is a no-op and never touches any built-in item or file.
    /// - Dependencies: current editor selection and transaction.
    private func remove(_ confirmed: PersonalSkillNoteSummary, visit: UUID) {
        guard editing, confirmationVisit == visit, target == confirmed, let editorGeneration else { return }
        confirmationVisit = nil
        fixture?.deletionAdmitted()
        run(requiring: editorGeneration) { db, receipt in
            try db.deletePersonalSkillNote(confirmed, expectedGeneration: receipt)
        } then: { _, _ in
            clearEditor()
            search()
        }
    }

    /// - Input: one explicitly requested bounded local operation.
    /// - Output: owned result or failure, never a stale UI callback.
    /// - What: keeps SQLite work off the main actor and revokes presentation on dismissal.
    /// - Dependencies: exact startup generation and view-local token.
    private func run<Value: Sendable>(requiring required: DatabaseStartupReadReceipt? = nil,
                                      _ operation: @escaping @Sendable (DatabaseManager, DatabaseStartupReadReceipt) throws -> Value,
                                      then finish: @escaping (Value, DatabaseStartupReadReceipt) -> Void) {
        guard !busy else { return }
        guard let receipt = database.startupReadReceipt, required.map({ $0 == receipt }) ?? true else {
            error = .unavailable
            return
        }
        let current = UUID()
        let db = database
        token = current
        busy = true
        error = nil
        task = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Value, PersonalSkillNoteError> in
                do { return .success(try operation(db, receipt)) }
                catch let failure as PersonalSkillNoteError { return .failure(failure) }
                catch { return .failure(.unavailable) }
            }.value
            guard !Task.isCancelled, token == current else { return }
            busy = false
            task = nil
            guard db.startupReadReceipt == receipt else {
                error = .unavailable
                return
            }
            switch result {
            case let .success(value): finish(value, receipt)
            case let .failure(failure): error = failure
            }
        }
    }

    /// - Input: common settings copy key.
    /// - Output: text in the current display locale.
    /// - What: keeps note content separate and literal.
    /// - Dependencies: AppLocalization.
    private func label(_ key: AppLocalizationKey) -> String { AppLocalization.string(key, language: language) }
}

private struct PersonalSkillNotesCaptureStyle: PrimitiveButtonStyle {
    let control: PersonalSkillNoteControl
    let observe: @MainActor (PersonalSkillNoteControl, PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: actual SwiftUI button configuration.
    /// - Output: its label with fixture-only observation.
    /// - What: preserves the real action for non-visible test invocation.
    /// - Dependencies: native primitive button configuration.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { observe(control, configuration) }
    }
}
