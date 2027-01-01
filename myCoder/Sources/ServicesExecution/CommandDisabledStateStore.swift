import Foundation
import MyCoderStorage

/// One owned disabled-command state. All mutations are per-name and report
/// actual commit/refusal rather than replacing a stale list from another window.
package protocol CommandDisabledStateStore {
    /// - Input: the state owner. - Output: its exact disabled command names.
    /// - What: read without mutation. - Dependencies: concrete state store.
    func disabledCommandNames() throws -> [String]
    /// - Input: exact name and desired flag; nil means toggle.
    /// - Output: the committed disabled flag.
    /// - What: atomically set/toggle one entry. - Dependencies: concrete state store.
    func changeDisabledCommandName(_ name: String, disabled: Bool?) throws -> Bool
}

/// Explicit app SQLite adapter; no default connection or preference fallback.
package struct OwnedCommandDisabledStateStore: CommandDisabledStateStore, Sendable {
    private let database: DatabaseManager
    private let generation: DatabaseStartupReadReceipt?

    /// - Input: exact owning application database.
    /// - Output: one inert captured settings adapter.
    /// - What: captures only the already prepared generation, with no implicit creation.
    /// - Dependencies: DatabaseManager startup read receipt.
    package init(database: DatabaseManager) {
        self.database = database
        generation = database.startupReadReceipt
    }

    /// - Input: captured app database. - Output: its exact disabled filenames.
    /// - What: read only the retained prepared owner. - Dependencies: DatabaseManager.
    package func disabledCommandNames() throws -> [String] {
        guard let generation else { throw CommandFileError.settingsUnavailable }
        return try database.commandDisabledNames(expectedGeneration: generation)
    }

    /// - Input: exact filename and target flag (nil toggles).
    /// - Output: durable disabled flag.
    /// - What: commit only to the retained prepared owner. - Dependencies: DatabaseManager.
    package func changeDisabledCommandName(_ name: String, disabled: Bool?) throws -> Bool {
        guard let generation else { throw CommandFileError.settingsUnavailable }
        return try database.changeCommandDisabled(name: name, disabled: disabled, expectedGeneration: generation)
    }

    /// - Input: exact original/destination command names and synchronous file operation.
    /// - Output: actual owner-bound update, with a fail-closed destination during rename.
    /// - What: hold the same DB lifecycle owner through bounded file I/O, without ambient state.
    /// - Dependencies: DatabaseManager.performOwnedCommandFileUpdate.
    package func performFileUpdate(from old: String, to new: String, fileUpdate: () throws -> Void) throws {
        guard let generation else { throw CommandFileError.settingsUnavailable }
        try database.performOwnedCommandFileUpdate(from: old, to: new,
            expectedGeneration: generation, fileUpdate: fileUpdate)
    }
}
