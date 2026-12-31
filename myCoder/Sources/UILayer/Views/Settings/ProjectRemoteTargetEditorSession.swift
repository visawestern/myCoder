import Foundation
import Observation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// One actual settings-sheet visit, never a tool or authorization source.
/// The gesture validates the original displayed row selection before any write;
/// bounded metadata reads/writes retain the exact visit off the main actor.
@MainActor @Observable
final class ProjectRemoteTargetEditorSession: Identifiable {
    nonisolated let id = UUID()
    let language: AppLanguage
    let projectName: String
    let projectRoot: String
    private let registry: WindowProjectRemoteTargetRegistry?
    private var closed = false
    private var operation = UUID()
    private(set) var busy = false
    private(set) var requiresReopen = false
    private(set) var failure: ProjectRemoteTargetRegistryFailure?
    private(set) var page: ProjectRemoteTargetListPage?
    private(set) var formID: UUID?
    private(set) var editing: ManagedProjectRemoteTargetRecord?
    private(set) var revokeID: UUID?
    private(set) var pendingRevoke: ManagedProjectRemoteTargetRecord?
    var draft = ProjectRemoteTargetEditorDraft()

    init(row: WindowProjectRemoteTargetSettingsRow, database: DatabaseBridge, language: AppLanguage) {
        self.language = language
        projectName = row.entry.name
        let entry = row.entry
        do {
            let captured = try WindowProjectRemoteTargetRegistry(row: row, database: database)
            registry = captured
            projectRoot = captured.projectRoot
        } catch let error as ProjectRemoteTargetRegistryFailure {
            registry = nil
            projectRoot = entry.path
            failure = error
            requiresReopen = true
        } catch {
            registry = nil
            projectRoot = entry.path
            failure = .unavailable
            requiresReopen = true
        }
    }

    var formVisible: Bool { formID != nil }
    var canInteract: Bool { registry != nil && !closed && !busy && !requiresReopen }
    var canPage: Bool { canInteract && !formVisible && pendingRevoke == nil }
    var canModify: Bool { canPage && page != nil }

    /// - Input: current sheet visit.
    /// - Output: first passive page, or safe failure.
    /// - What: explicitly restart live pagination after edits, never recapture a replacement owner.
    /// - Dependencies: bounded page read and retained registry.
    func firstPage() async {
        guard canPage else { return }
        if let result = await perform({ try $0.page() }) { page = result }
    }

    /// - Input: actual displayed page and its exact continuation.
    /// - Output: the next bounded passive page, replacing the old slice.
    /// - What: never silently accumulate or follow a foreign cursor.
    /// - Dependencies: keyset page and original registry visit.
    func nextPage() async {
        guard canPage, let cursor = page?.nextCursor else { return }
        if let result = await perform({ try $0.page(after: cursor) }) { page = result }
    }

    /// - Input: explicit Add control on an available current page.
    /// - Output: empty local draft, no stored mutation.
    /// - What: begin editing metadata only.
    /// - Dependencies: current sheet state.
    func beginAdd() {
        guard canModify else { return }
        failure = nil
        editing = nil
        draft = .init()
        formID = UUID()
    }

    /// - Input: one actual displayed metadata row.
    /// - Output: draft with that exact record revision.
    /// - What: reject stale or foreign UI callbacks before showing the form.
    /// - Dependencies: current displayed-page record equality.
    func beginEdit(_ record: ManagedProjectRemoteTargetRecord) {
        guard canModify, page?.records.contains(record) == true else { return }
        failure = nil
        editing = record
        draft = .init(target: record.target)
        formID = UUID()
    }

    /// - Input: explicit Cancel while editing.
    /// - Output: local form removed, no storage operation.
    /// - What: leave every persisted record unchanged.
    /// - Dependencies: sheet state and local draft.
    func cancelForm(id: UUID) {
        guard canInteract, formID == id else { return }
        clearForm()
        failure = nil
    }

    /// - Input: explicit Save with the current literal metadata fields.
    /// - Output: committed passive record and refreshed first page, or safe failure.
    /// - What: do not repeat a committed mutation if the subsequent read fails.
    /// - Dependencies: Core draft validation, exact edit receipt and detached registry operation.
    func save(id: UUID) async {
        guard canInteract, formID == id else { return }
        guard let input = draft.validated() else {
            failure = .invalidInput
            return
        }
        let selected = editing
        let completed = await perform { registry in
            if let selected { return try registry.replace(selected, input: input) }
            return try registry.add(input)
        }
        guard completed != nil else { return }
        clearForm()
        page = nil
        await firstPage()
    }

    /// - Input: user clicked Remove on a current displayed row.
    /// - Output: an explicit local confirmation proposal only.
    /// - What: no revocation occurs until the separate confirmation action.
    /// - Dependencies: current-page exact record.
    func requestRevoke(_ record: ManagedProjectRemoteTargetRecord) {
        guard canModify, page?.records.contains(record) == true else { return }
        failure = nil
        pendingRevoke = record
        revokeID = UUID()
    }

    /// - Input: explicit Cancel on the local confirmation.
    /// - Output: dismissed pending proposal.
    /// - What: no database or host action.
    /// - Dependencies: sheet state.
    func cancelRevoke(id: UUID) {
        guard canInteract, revokeID == id else { return }
        clearRevoke()
    }

    /// - Input: explicit confirmation of the currently displayed removal.
    /// - Output: scrubbed registration and refreshed metadata, or safe failure.
    /// - What: retain the exact record, no host traffic or broad permission change.
    /// - Dependencies: page identity and detached exact revoke.
    func confirmRevoke(id: UUID) async {
        guard canInteract, revokeID == id, let selected = pendingRevoke,
              page?.records.contains(selected) == true else { return }
        let completed = await perform { registry in
            try registry.revoke(selected)
            return true
        }
        clearRevoke()
        guard completed == true else { return }
        page = nil
        await firstPage()
    }

    /// - Input: sheet closure/detachment.
    /// - Output: no future callback may publish into this editor.
    /// - What: retire the UI visit; an explicitly committed metadata write is not falsely rolled back.
    /// - Dependencies: immutable operation ticket.
    func close() {
        closed = true
        operation = UUID()
        page = nil
        clearRevoke()
        clearForm()
        busy = false
    }

    /// - Input: no additional input.
    /// - Output: local form reset.
    /// - What: clear stale edit selection after a successful save or explicit cancel.
    /// - Dependencies: local presentation state.
    private func clearForm() {
        formID = nil
        editing = nil
        draft = .init()
    }

    /// - Input: no additional input.
    /// - Output: remove local proposal and retire its unique identity.
    /// - What: prevent a stale confirmation from affecting a later selected row.
    /// - Dependencies: local proposal state.
    private func clearRevoke() {
        revokeID = nil
        pendingRevoke = nil
    }

    /// - Input: one synchronous passive registry operation with immutable arguments.
    /// - Output: its typed value only while this exact sheet remains current.
    /// - What: keep SQLite work off main; map unknown failures, retire stale publication.
    /// - Dependencies: detached task, exact operation ticket and safe failure enum.
    private func perform<Value: Sendable>(_ action: @escaping @Sendable (WindowProjectRemoteTargetRegistry) throws -> Value)
        async -> Value? {
        guard canInteract, let registry else { return nil }
        busy = true
        failure = nil
        let ticket = UUID()
        operation = ticket
        let work = Task.detached(priority: .userInitiated) { () -> Result<Value, ProjectRemoteTargetRegistryFailure> in
            guard !Task.isCancelled else { return .failure(.unavailable) }
            do { return .success(try action(registry)) }
            catch let error as ProjectRemoteTargetRegistryFailure { return .failure(error) }
            catch { return .failure(.unavailable) }
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !closed, ticket == operation else { return nil }
        busy = false
        switch result {
        case .success(let value):
            // A completed explicit metadata write is not undone by cancellation.
            return value
        case .failure(let error):
            failure = error
            if error == .stale {
                requiresReopen = true
                page = nil
                clearRevoke()
                clearForm()
            }
            return nil
        }
    }
}
