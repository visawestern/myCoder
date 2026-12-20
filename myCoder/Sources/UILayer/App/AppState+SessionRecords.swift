import Foundation
import MyCoderCore

/// The active list owns each loaded chat. The selection stores a reference and
/// holds a record solely while the chat is outside the currently loaded list.
struct SessionRecordsState {
    private(set) var rows: [ChatSession] = []
    private var selectedIndex: Int?
    private var unloadedSelection: ChatSession?

    var selectedID: String? { selected?.id }
    var selected: ChatSession? {
        selectedIndex.map { rows[$0] } ?? unloadedSelection
    }

    /// - Input: chat id.
    /// - Output: stored row, or the selected off-list chat.
    /// - What: resolves the single in-memory record.
    /// - Dependencies: rows.
    func record(for id: String) -> ChatSession? {
        if let selected, selected.id == id { return selected }
        return rows.first(where: { $0.id == id })
    }

    /// - Input: the new list for this window.
    /// - Output: updated rows.
    /// - What: promotes a newly loaded selection, retains an off-list selection.
    /// - Dependencies: selected.
    mutating func replaceRows(_ replacement: [ChatSession]) {
        let previous = selected
        let index = previous.flatMap { old in
            replacement.firstIndex(where: { $0.id == old.id })
        }
        rows = replacement
        selectedIndex = index
        unloadedSelection = index == nil ? previous : nil
    }

    /// - Input: a list/sidebar row or nil.
    /// - Output: updated selection.
    /// - What: selecting a cached row cannot overwrite a loaded record.
    /// - Dependencies: rows.
    mutating func select(_ session: ChatSession?) {
        guard session?.id != selectedID else { return }
        let index = session.flatMap { chosen in
            rows.firstIndex(where: { $0.id == chosen.id })
        }
        selectedIndex = index
        unloadedSelection = index == nil ? session : nil
    }

    /// - Input: chat id and field mutation.
    /// - Output: updated row.
    /// - What: edits either the loaded record or its off-list counterpart, never both.
    /// - Dependencies: rows, unloadedSelection.
    mutating func update(id: String, _ mutate: (inout ChatSession) -> Void) {
        if let index = rows.firstIndex(where: { $0.id == id }) {
            mutate(&rows[index])
        } else if var unloaded = unloadedSelection, unloaded.id == id {
            mutate(&unloaded)
            unloadedSelection = unloaded
        }
    }
}

extension AppState {
    package var sessions: [ChatSession] {
        get { sessionRecords.rows }
        set {
            let oldMode = sessionRecords.selected?.contextModeRaw
            sessionRecords.replaceRows(newValue)
            if oldMode != sessionRecords.selected?.contextModeRaw {
                applyContextModeForSelectedSession()
            }
        }
    }

    /// Assigning a row selects its identity; edits go through updateSessionRecord.
    package var selectedSession: ChatSession? {
        get { sessionRecords.selected }
        set {
            let previousID = sessionRecords.selectedID
            sessionRecords.select(newValue)
            if previousID != sessionRecords.selectedID {
                presentation.projectlessBindingSelectionGeneration = UUID()
                hideSpecWizardIfHostLeft()
            }
            applyContextModeForSelectedSession()
        }
    }

    /// - Input: chat id and field mutation.
    /// - Output: updated projection.
    /// - What: updates a session once; selecting a chat is a separate action.
    /// - Dependencies: SessionRecordsState.
    func updateSessionRecord(id: String, _ mutate: (inout ChatSession) -> Void) {
        guard sessionRecords.record(for: id) != nil else { return }
        sessionRecords.update(id: id, mutate)
    }
}
