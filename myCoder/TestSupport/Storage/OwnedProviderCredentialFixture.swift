import Foundation
import MyCoderCore
import MyCoderStorage

/// Explicit synthetic SQL owner for credential and route tests. Construction
/// does not touch the app's database, standard preferences or network.
package struct OwnedProviderCredentialFixture {
    package let database: DatabaseManager
    package let store: ProviderAPIKeyStore
    package let bridge: DatabaseBridge

    private enum Failure: Error { case unpreparedDatabase }

    /// Every instance has independent memory SQL and an unrelated project root.
    package init() throws {
        let database = DatabaseManager.createInMemory()
        guard let generation = database.startupReadReceipt else { throw Failure.unpreparedDatabase }
        let backend = SQLiteOwnedProviderCredentialBackend(database: database, expectedGeneration: generation)
        try backend.prepareTable()
        let store = ProviderAPIKeyStore(ownedBackend: backend)
        self.database = database
        self.store = store
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mycoder-synthetic-credential-projects-" + UUID().uuidString, isDirectory: true)
        self.bridge = DatabaseBridge(db: database, projectHomeDirectory: root, apiKeyStore: store)
    }
}
