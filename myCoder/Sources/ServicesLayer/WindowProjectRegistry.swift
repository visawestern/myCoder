import Foundation
import MyCoderStorage

/// A project-management operation keeps the registry belonging to the
/// window that started it, including across a file panel or progress wait.
package struct WindowProjectRegistry: Sendable {
    private let store: DatabaseManager

    package init(database: DatabaseBridge) {
        store = database.db
    }

    /// - Input: none.
    /// - Output: this owner's registry.
    /// - What: reads through the bridge captured by the window.
    /// - Dependencies: ProjectRegistryStore.
    package func entries() -> [ProjectRegistryEntry] {
        ProjectRegistryStore.load(store: store)
    }

    /// - Input: the replacement list for this owner.
    /// - Output: none; errors propagate.
    /// - What: writes only to the captured registry.
    /// - Dependencies: ProjectRegistryStore.
    package func replace(_ entries: [ProjectRegistryEntry]) throws {
        try ProjectRegistryStore.replace(entries, store: store)
    }

    /// - Input: owner-local project ID.
    /// - Output: none; errors propagate.
    /// - What: unarchives the project in the captured registry.
    /// - Dependencies: ProjectRegistryStore.
    package func restore(id: String) throws {
        try ProjectRegistryStore.restore(id: id, store: store)
    }

    /// - Input: owner-local project ID and approved new project path.
    /// - Output: none; errors propagate.
    /// - What: relinks the record in the captured registry.
    /// - Dependencies: ProjectRegistryStore.
    package func relink(id: String, toNewPath path: String) throws {
        try ProjectRegistryStore.relink(id: id, toNewPath: path, store: store)
    }

    /// - Input: owner defaults and chosen output URL.
    /// - Output: true when the backup is written.
    /// - What: exports matching settings and registry.
    /// - Dependencies: AppConfigurationBackupStore.
    package func exportConfiguration(defaults: UserDefaults, to url: URL) -> Bool {
        AppConfigurationBackupStore.export(defaults: defaults, to: url, registry: entries())
    }

    /// - Input: approved source URL and owner defaults.
    /// - Output: true when the backup is imported.
    /// - What: replaces only the registry belonging to this window.
    /// - Dependencies: AppConfigurationBackupStore.
    package func importConfiguration(from url: URL, defaults: UserDefaults) -> Bool {
        AppConfigurationBackupStore.import(from: url, defaults: defaults, store: store)
    }
}
