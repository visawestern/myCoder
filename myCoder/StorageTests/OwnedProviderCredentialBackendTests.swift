import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Profile-free provider credential database ownership")
struct OwnedProviderCredentialBackendTests {
    /// Construct against an actual prepared synthetic owner, never .shared.
    private func backend(_ manager: DatabaseManager) throws -> SQLiteOwnedProviderCredentialBackend {
        SQLiteOwnedProviderCredentialBackend(
            database: manager, expectedGeneration: try #require(manager.startupReadReceipt))
    }

    /// Preserve the public not-found contract instead of accepting arbitrary errors.
    private func expectNotFound(_ read: () throws -> String) {
        do {
            _ = try read()
            Issue.record("Expected missing synthetic credential")
        } catch let error as ProviderAPIKeyError {
            guard case .notFound = error else {
                Issue.record("Expected notFound")
                return
            }
        } catch {
            Issue.record("Expected typed notFound")
        }
    }

    @Test("Construction/read never creates schema; explicit preparation preserves rows")
    func explicitPreparationOnly() throws {
        let manager = DatabaseManager.createInMemory()
        let owner = try backend(manager)
        let store = ProviderAPIKeyStore(ownedBackend: owner)
        let db = try #require(manager.db)
        let before = try db.scalar("PRAGMA main.schema_version") as? Int64
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.incompatibleSchema) {
            _ = try store.getAPIKey(for: "fictional")
        }
        #expect(try db.scalar("PRAGMA main.schema_version") as? Int64 == before)
        #expect(try db.scalar("SELECT type FROM main.sqlite_schema WHERE name='provider_credentials_owned_v1'") == nil)
        try owner.prepareTable()
        expectNotFound { try store.getAPIKey(for: "fictional") }
        #expect(try store.readOwnedProviderIDs().isEmpty)
        try store.saveAPIKey("synthetic-kept-value", for: "fictional")
        try owner.prepareTable()
        #expect(try store.getAPIKey(for: "fictional") == "synthetic-kept-value")
    }

    @Test("Two SQLite owners and two credential namespaces are independent")
    func independentOwners() throws {
        let a = DatabaseManager.createInMemory(), b = DatabaseManager.createInMemory()
        let ownerA = try backend(a), ownerB = try backend(b)
        try ownerA.prepareTable()
        try ownerB.prepareTable()
        let first = ProviderAPIKeyStore(ownedBackend: ownerA)
        let second = ProviderAPIKeyStore(ownedBackend: ownerB)
        try first.saveAPIKey("synthetic-a-key", for: "same")
        try first.saveSecret("synthetic-a-secret", identifier: "same")
        expectNotFound { try second.getAPIKey(for: "same") }
        expectNotFound { try second.getSecret(identifier: "same") }
        try second.saveAPIKey("synthetic-b-key", for: "same")
        try second.saveSecret("synthetic-b-secret", identifier: "same")
        try first.saveSecret("synthetic-only-secret", identifier: "secret-only")
        #expect(first.hasAPIKey(for: "same"))
        #expect(try first.containsOwnedAPIKey(for: "same"))
        #expect(first.getAllProviderIDs() == ["same"])
        #expect(try first.readOwnedProviderIDs() == ["same"])
        #expect(try first.getAPIKey(for: "same") == "synthetic-a-key")
        #expect(try first.getSecret(identifier: "same") == "synthetic-a-secret")
        try first.saveAPIKey("synthetic-a-updated", for: "same")
        #expect(try first.getAPIKey(for: "same") == "synthetic-a-updated")
        try first.deleteAPIKey(for: "same")
        try first.deleteAPIKey(for: "same")
        expectNotFound { try first.getAPIKey(for: "same") }
        #expect(!first.hasAPIKey(for: "same"))
        #expect(try first.containsOwnedAPIKey(for: "same") == false)
        #expect(try first.getSecret(identifier: "same") == "synthetic-a-secret")
        try first.deleteSecret(identifier: "same")
        expectNotFound { try first.getSecret(identifier: "same") }
        #expect(try second.getAPIKey(for: "same") == "synthetic-b-key")
        #expect(try second.getSecret(identifier: "same") == "synthetic-b-secret")
    }

    @Test("File reopen retains credentials; retired owner cannot mutate successor")
    func fileReopenAndRetiredReceipt() throws {
        let scratch = try TestDatabaseScratch.directory("owned-provider-synthetic")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { manager.disconnectForReset() }
        let old = try backend(manager)
        try old.prepareTable()
        let first = ProviderAPIKeyStore(ownedBackend: old)
        try first.saveAPIKey("synthetic-first-generation", for: "same")
        try first.saveSecret("synthetic-password", identifier: "same")
        manager.disconnectForReset()
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.staleOwner) {
            _ = try first.getAPIKey(for: "same")
        }
        manager.reopenAfterReset() // no wipe or unlink
        let successor = ProviderAPIKeyStore(ownedBackend: try backend(manager))
        #expect(try successor.getAPIKey(for: "same") == "synthetic-first-generation")
        #expect(try successor.getSecret(identifier: "same") == "synthetic-password")
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.staleOwner) {
            try first.saveAPIKey("synthetic-stale", for: "same")
        }
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.staleOwner) {
            try first.deleteSecret(identifier: "same")
        }
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.staleOwner) {
            _ = try first.readOwnedProviderIDs()
        }
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.staleOwner) {
            _ = try first.containsOwnedAPIKey(for: "same")
        }
        #expect(try successor.getAPIKey(for: "same") == "synthetic-first-generation")
        #expect(try successor.getSecret(identifier: "same") == "synthetic-password")
    }

    @Test("Exact bytes retain empty strings, embedded NUL and decomposed Unicode")
    func exactByteIdentity() throws {
        let manager = DatabaseManager.createInMemory()
        let owner = try backend(manager)
        try owner.prepareTable()
        let store = ProviderAPIKeyStore(ownedBackend: owner)
        let decomposed = "e\u{0301}", composed = "\u{00E9}"
        let value = "synthetic-\u{0000}-e\u{0301}"
        try store.saveAPIKey(value, for: decomposed)
        try store.saveAPIKey("other", for: composed)
        try store.saveAPIKey("", for: "")
        #expect(Data(try store.getAPIKey(for: decomposed).utf8) == Data(value.utf8))
        #expect(try store.getAPIKey(for: composed) == "other")
        #expect(try store.getAPIKey(for: "") == "")
        #expect(store.hasAPIKey(for: ""))
        let ids = try store.readOwnedProviderIDs().map { Data($0.utf8) }
        #expect(Set(ids) == Set([Data(), Data(decomposed.utf8), Data(composed.utf8)]))
        try store.deleteAPIKey(for: decomposed)
        expectNotFound { try store.getAPIKey(for: decomposed) }
        #expect(try store.getAPIKey(for: composed) == "other")
    }

    @Test("Malformed bytes and missing schema fail closed; no fallback or schema recreation")
    func malformedDataAndNoFallback() throws {
        let manager = DatabaseManager.createInMemory()
        let owner = try backend(manager)
        try owner.prepareTable()
        let store = ProviderAPIKeyStore(ownedBackend: owner)
        try store.saveAPIKey("synthetic-valid-other", for: "good")
        let db = try #require(manager.db)
        try db.run("INSERT INTO main.provider_credentials_owned_v1(kind, identifier, value) VALUES (?, ?, ?)",
                   Int64(1), Blob(bytes: [1] + Array("bad".utf8)), Blob(bytes: [1, 255]))
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.invalidStoredValue) {
            _ = try store.getAPIKey(for: "bad")
        }
        #expect(try store.getAPIKey(for: "good") == "synthetic-valid-other")
        try db.execute("DROP TABLE main.provider_credentials_owned_v1")
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.incompatibleSchema) {
            try store.saveAPIKey("synthetic-must-not-fallback", for: "bad")
        }
        #expect(try db.scalar("SELECT type FROM main.sqlite_schema WHERE name='provider_credentials_owned_v1'") == nil)
    }

    @Test("Unbound inspection fails before standard preferences; unexpected SQL triggers refuse writes")
    func explicitOwnerAndTriggerDenial() throws {
        let unbound = ProviderAPIKeyStore() // construction is inert
        #expect(throws: ProviderCredentialOwnerError.notExplicitOwner) {
            _ = try unbound.readOwnedProviderIDs()
        }
        #expect(throws: ProviderCredentialOwnerError.notExplicitOwner) {
            _ = try unbound.containsOwnedAPIKey(for: "synthetic")
        }
        #expect(throws: ProviderCredentialOwnerError.notExplicitOwner) {
            _ = try unbound.readOwnedAPIKey(for: "synthetic")
        }
        #expect(throws: ProviderCredentialOwnerError.notExplicitOwner) {
            _ = try unbound.readOwnedSecret(identifier: "synthetic")
        }
        let manager = DatabaseManager.createInMemory()
        let owner = try backend(manager)
        try owner.prepareTable()
        let store = ProviderAPIKeyStore(ownedBackend: owner)
        let db = try #require(manager.db)
        try db.execute("""
            CREATE TRIGGER shadow_provider_value AFTER INSERT ON provider_credentials_owned_v1
            BEGIN UPDATE provider_credentials_owned_v1 SET value = X'0161'; END
            """)
        #expect(throws: SQLiteOwnedProviderCredentialBackend.Failure.incompatibleSchema) {
            try store.saveAPIKey("synthetic-blocked", for: "same")
        }
        #expect(try db.scalar("SELECT COUNT(*) FROM main.provider_credentials_owned_v1") as? Int64 == 0)
        try db.execute("DROP TRIGGER shadow_provider_value")
        try store.saveAPIKey("synthetic-correct", for: "same")
        #expect(try store.getAPIKey(for: "same") == "synthetic-correct")
    }
}
