import Foundation
import MyCoderCore
import MyCoderStorage

/// Non-serializable settings display row. Its selection was captured with the
/// actual registry record; a path string alone is never sufficient to open an editor.
package struct WindowProjectRemoteTargetSettingsRow: Identifiable {
    // Swift String equality canonicalizes composed/decomposed Unicode; SQLite
    // registry identity is byte-exact. Use the original stored ID for ForEach.
    package let id: Data
    package let entry: ProjectRegistryEntry
    fileprivate let selection: ProjectRemoteTargetRegistrySelection?
    fileprivate let bridge: DatabaseBridge

    /// - Input: the settings window's exact database bridge.
    /// - Output: the existing project Admin list carrying opaque original row selections.
    /// - What: one atomic storage snapshot, preserving the former read-only project list if
    ///   passive metadata is unavailable. A fallback row cannot open a metadata editor.
    /// - Dependencies: exact snapshot storage reader and existing registry entry mapping.
    package static func load(database: DatabaseBridge) -> [Self] {
        let store = database.db
        do {
            let rows = try store.projectRemoteTargetSettingsProjects()
            return rows.map { row in
                let entry = ProjectRegistryStore.entry(from: row.record)
                let exactDisplay = entry.path.utf8.elementsEqual(row.record.path.utf8)
                    && entry.id.utf8.elementsEqual(row.record.id.utf8)
                return .init(id: Data(row.record.id.utf8), entry: entry,
                             selection: exactDisplay ? row.selection : nil, bridge: database)
            }
        } catch {
            // Retain existing project administration without metadata admission.
            // Keep raw row IDs even if display normalization changes their spelling.
            do {
                return try store.getAllProjects().map { record in
                    .init(id: Data(record.id.utf8), entry: ProjectRegistryStore.entry(from: record),
                          selection: nil, bridge: database)
                }
            } catch { return [] }
        }
    }
}

/// Passive editor visit validated from the original displayed row selection and
/// exact window database. Subsequent operations never consult a current workspace,
/// a fresh path selection, global shared storage or tool text.
package struct WindowProjectRemoteTargetRegistry: Sendable {
    private let store: DatabaseManager
    private let visit: ProjectRemoteTargetRegistryVisit

    package let projectName: String
    package var projectRoot: String { String(decoding: visit.project.registeredRoot, as: UTF8.self) }

    package init(row: WindowProjectRemoteTargetSettingsRow, database: DatabaseBridge) throws {
        guard row.bridge === database else { throw ProjectRemoteTargetRegistryFailure.stale }
        guard !row.entry.isArchived, let selection = row.selection
        else { throw ProjectRemoteTargetRegistryFailure.unavailable }
        let store = database.db
        let captured = try store.captureProjectRemoteTargetRegistry(selection: selection)
        guard captured.project.registeredRoot == Data(row.entry.path.utf8)
        else { throw ProjectRemoteTargetRegistryFailure.stale }
        self.store = store
        visit = captured
        projectName = row.entry.name
    }

    /// - Input: optional cursor from this editor and bounded metadata page size.
    /// - Output: this original project's current passive page.
    /// - What: never read another project's targets or confer a permission.
    /// - Dependencies: captured database visit and Storage owner-scoped list.
    package func page(after cursor: ProjectRemoteTargetListCursor? = nil, limit: Int = 50) throws
        -> ProjectRemoteTargetListPage {
        try store.listProjectRemoteTargets(visit: visit, after: cursor, limit: limit)
    }

    /// - Input: explicitly validated remote address and expected public fingerprint metadata.
    /// - Output: newly saved passive record.
    /// - What: persist metadata only for the original project, with no connection or grant.
    /// - Dependencies: exact visit and Storage create.
    package func add(_ input: ProjectRemoteTargetEditorInput) throws -> ManagedProjectRemoteTargetRecord {
        try store.createProjectRemoteTarget(visit: visit, endpoint: input.endpoint,
            remoteRoot: input.remoteRoot, hostKeySHA256: input.hostKeySHA256)
    }

    /// - Input: exact original editor row and explicit replacement metadata.
    /// - Output: next revision or a presentation-safe stale failure.
    /// - What: prevent a foreign editor's row from authorizing a replacement even on the same database.
    /// - Dependencies: same-visit row equality and Storage compare-and-swap.
    package func replace(_ record: ManagedProjectRemoteTargetRecord, input: ProjectRemoteTargetEditorInput) throws
        -> ManagedProjectRemoteTargetRecord {
        guard record.belongs(to: visit) else { throw ProjectRemoteTargetRegistryFailure.stale }
        return try store.replaceProjectRemoteTarget(record, endpoint: input.endpoint,
            remoteRoot: input.remoteRoot, hostKeySHA256: input.hostKeySHA256)
    }

    /// - Input: confirmed exact row from this editor.
    /// - Output: one revoked local registration or explicit stale failure.
    /// - What: no server contact or changes outside passive metadata.
    /// - Dependencies: same-visit row predicate and Storage revoke.
    package func revoke(_ record: ManagedProjectRemoteTargetRecord) throws {
        guard record.belongs(to: visit) else { throw ProjectRemoteTargetRegistryFailure.stale }
        try store.revokeProjectRemoteTarget(record)
    }
}
