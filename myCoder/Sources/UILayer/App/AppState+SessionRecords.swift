import Foundation
import Observation
import MyCoderCore

/// Each window owns one record per loaded chat. A selection stores an index
/// into those rows, or the record itself only while it is outside the list.
@MainActor
@Observable
final class SessionRecordsState {
    @ObservationIgnored private var loadedRows: [ChatSession] = []
    @ObservationIgnored private var selectedIndex: Int?
    @ObservationIgnored private var unloadedSelection: ChatSession?

    private enum Projection: CaseIterable, Hashable {
        case rows, selected, identity
    }

    struct SelectionReceipt: Sendable {
        fileprivate let revision: UInt64
        let changed: Bool
        // Diagnostic receipt only: unchanged active revision semantics. Capture
        // the actual chat/directory ownership before notifying synchronous readers.
        let ownershipEpoch: UInt64
    }

    @ObservationIgnored private var pending: Set<Projection> = []
    @ObservationIgnored private var isNotifying = false
    @ObservationIgnored private var deferredDrain = false
    @ObservationIgnored private var selectionRevision: UInt64 = 0
    @ObservationIgnored private var ownershipRevision: UInt64 = 0

    // Independent projections: a background row edit updates the list but
    // must not wake the selected chat, and a goal edit must not look like navigation.
    var rows: [ChatSession] {
        access(keyPath: \.rows)
        return loadedRows
    }

    /// Exact visit for an already issued UI request. Even A → B → A moves it forward.
    var selectionEpoch: UInt64 { selectionRevision }

    /// Pure presentation ownership stamp, including exact directory changes.
    var ownershipEpoch: UInt64 { ownershipRevision }

    var selectedID: String? {
        access(keyPath: \.selectedID)
        return selectedValue?.id
    }

    var selected: ChatSession? {
        access(keyPath: \.selected)
        return selectedValue
    }

    private var selectedValue: ChatSession? {
        selectedIndex.map { loadedRows[$0] } ?? unloadedSelection
    }

    private var ownershipIdentity: (id: String?, directory: String?) {
        (selectedValue?.id, selectedValue?.directory)
    }

    /// - Input: the selected ownership bytes before the existing record write.
    /// - Output: a passive revision only when selected ID or directory changed.
    /// - What: does not change selectionRevision, records, observation or routing.
    /// - Dependencies: current selected record and exact optional UTF-8 identity.
    private func noteOwnershipChange(from previous: (id: String?, directory: String?)) {
        let current = ownershipIdentity
        if !WorkspaceSceneSelectionScope.sameBytes(previous.id, current.id)
            || !WorkspaceSceneSelectionScope.sameBytes(previous.directory, current.directory) {
            ownershipRevision &+= 1
        }
    }

    /// - Input: chat id.
    /// - Output: stored row, or the selected off-list chat.
    /// - What: resolves the single in-memory record.
    /// - Dependencies: loadedRows, selectedValue.
    func record(for id: String) -> ChatSession? {
        if let selectedValue, selectedValue.id == id { return selectedValue }
        return loadedRows.first(where: { $0.id == id })
    }

    /// - Input: the new list for this window.
    /// - Output: updated rows.
    /// - What: promotes a newly loaded selection, retains an off-list selection.
    /// - Dependencies: selectedValue, notify.
    func replaceRows(_ replacement: [ChatSession]) {
        let previousOwner = ownershipIdentity
        let previous = selectedValue
        let index = previous.flatMap { old in
            replacement.firstIndex(where: { $0.id == old.id })
        }
        loadedRows = replacement
        selectedIndex = index
        unloadedSelection = index == nil ? previous : nil
        noteOwnershipChange(from: previousOwner)
        // The replacement can supply fresher fields, but never a new selected ID.
        notify(index == nil ? [.rows] : [.rows, .selected])
    }

    /// - Input: a list/sidebar row or nil.
    /// - Output: the exact selection revision, even for a same-ID repeat.
    /// - What: selecting a cached row cannot overwrite a loaded record.
    /// - Dependencies: loadedRows, selectedValue, notify.
    func select(_ session: ChatSession?) -> SelectionReceipt {
        guard session?.id != selectedValue?.id else {
            return SelectionReceipt(revision: selectionRevision, changed: false, ownershipEpoch: ownershipRevision)
        }
        let previousOwner = ownershipIdentity
        let index = session.flatMap { chosen in
            loadedRows.firstIndex(where: { $0.id == chosen.id })
        }
        selectedIndex = index
        unloadedSelection = index == nil ? session : nil
        selectionRevision &+= 1
        noteOwnershipChange(from: previousOwner)
        let receipt = SelectionReceipt(revision: selectionRevision, changed: true, ownershipEpoch: ownershipRevision)
        notify([.identity, .selected])
        return receipt
    }

    /// - Input: the receipt from the selection being completed.
    /// - Output: true unless another selection superseded this exact revision.
    /// - What: catches even a switch away and back to the same chat.
    /// - Dependencies: selectionRevision.
    func isCurrent(_ receipt: SelectionReceipt) -> Bool {
        selectionRevision == receipt.revision
    }

    /// - Input: chat id and field mutation.
    /// - Output: updated row.
    /// - What: edits either the loaded record or its off-list counterpart, never both.
    /// - Dependencies: loadedRows, unloadedSelection, notify.
    func update(id: String, _ mutate: (inout ChatSession) -> Void) {
        let previousOwner = ownershipIdentity
        if let index = loadedRows.firstIndex(where: { $0.id == id }) {
            mutate(&loadedRows[index])
            noteOwnershipChange(from: previousOwner)
            notify(index == selectedIndex ? [.rows, .selected] : [.rows])
        } else if var unloaded = unloadedSelection, unloaded.id == id {
            mutate(&unloaded)
            unloadedSelection = unloaded
            noteOwnershipChange(from: previousOwner)
            notify([.selected])
        }
    }

    /// - Input: projections affected by the already committed state.
    /// - Output: queued invalidations to deliver outside any active registrar callback.
    /// - What: nested writes never recurse into Observation, and new observers
    ///   still receive changes that occurred after they subscribed.
    /// - Dependencies: drainNotifications.
    private func notify(_ changed: Set<Projection>) {
        pending.formUnion(changed)
        guard !isNotifying, !deferredDrain else { return }
        drainNotifications()
    }

    /// - Input: projections awaiting notification.
    /// - Output: an empty queue or a follow-up main-actor drain.
    /// - What: bounds synchronous delivery if a reader continuously re-subscribes
    ///   and writes; no invalidation is discarded when that work yields.
    /// - Dependencies: Observation.withMutation, Task.
    private func drainNotifications() {
        isNotifying = true
        for _ in 0..<8 {
            if pending.isEmpty { break }
            for next in Projection.allCases where pending.remove(next) != nil {
                switch next {
                case .rows: withMutation(keyPath: \.rows) {}
                case .selected: withMutation(keyPath: \.selected) {}
                case .identity: withMutation(keyPath: \.selectedID) {}
                }
            }
        }
        isNotifying = false
        guard !pending.isEmpty else { return }
        deferredDrain = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.deferredDrain = false
            self.drainNotifications()
        }
    }

}

extension AppState {
    package var sessions: [ChatSession] {
        get { sessionRecords.rows }
        set { sessionRecords.replaceRows(newValue) }
    }

    /// Navigation readers need only identity, not the selected chat's mutable fields.
    package var selectedSessionID: String? { sessionRecords.selectedID }

    /// Assigning a row selects its identity; edits go through updateSessionRecord.
    package var selectedSession: ChatSession? {
        get { sessionRecords.selected }
        set { _ = selectSessionRecord(newValue) }
    }

    /// - Input: requested row or nil.
    /// - Output: the live revision after synchronous observers have run, or nil if superseded.
    /// - What: carries selection ownership to navigation effects without treating same-ID repeats as changes.
    /// - Dependencies: SessionRecordsState, hideSpecWizardIfHostLeft.
    func selectSessionRecord(_ session: ChatSession?) -> SessionRecordsState.SelectionReceipt? {
        let receipt = sessionRecords.select(session)
        guard sessionRecords.isCurrent(receipt) else { return nil }
        if receipt.changed {
            presentation.projectlessBindingSelectionGeneration = UUID()
            hideSpecWizardIfHostLeft()
        }
        return sessionRecords.isCurrent(receipt) ? receipt : nil
    }

    /// - Input: chat id and field mutation.
    /// - Output: updated projection.
    /// - What: updates a session once; selecting a chat is a separate action.
    /// - Dependencies: SessionRecordsState.
    func updateSessionRecord(id: String, _ mutate: (inout ChatSession) -> Void) {
        sessionRecords.update(id: id, mutate)
    }
}
