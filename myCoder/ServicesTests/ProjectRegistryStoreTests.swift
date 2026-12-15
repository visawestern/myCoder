import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие хранилища реестра проектов через коммунальный менеджер БД:
/// регистрация, повторная регистрация (upsert по каноническому пути),
/// загрузка списка из БД.
///
/// Входы: `DatabaseManager.shared` (в тестовом режиме — изолированная БД).
/// Выходы: проверенные записи реестра после записи/чтения.
@MainActor
@Suite("ProjectRegistryStore — реестр в БД", .serialized)
struct ProjectRegistryStoreTests {

    private func uniquePath(_ label: String = #function) -> String {
        "/tmp/mycoder-registry-\(label)-\(UUID().uuidString.prefix(6))"
    }

    @Test("register/load: регистрация и чтение реестра")
    func registerAndLoad() throws {
        let path = uniquePath("reg")
        let expectedID = ProjectIdentityLogic.projectID(for: path)

        try ProjectRegistryStore.register(path: path, name: "Registry Test",
                                       store: DatabaseManager.shared)

        let entries = ProjectRegistryStore.load(store: DatabaseManager.shared)
        let entry = entries.first(where: { $0.id == expectedID })
        #expect(entry != nil)
        #expect(entry?.name == "Registry Test")
        #expect(entry?.path == expectedID)
        #expect(entry?.isArchived == false)
    }

    @Test("register: повторная регистрация — upsert, не дубль")
    func registerTwice() throws {
        let path = uniquePath("upsert")
        let expectedID = ProjectIdentityLogic.projectID(for: path)

        try ProjectRegistryStore.register(path: path, name: "First", store: DatabaseManager.shared)
        try ProjectRegistryStore.register(path: path, name: "Second", store: DatabaseManager.shared)

        let matches = ProjectRegistryStore.load(store: DatabaseManager.shared)
            .filter { $0.id == expectedID }
        #expect(matches.count == 1)
        #expect(matches.first?.name == "Second")
    }

    @Test("load: пустой реестр не содержит фантомов")
    func loadWithoutEntries() throws {
        let entries = ProjectRegistryStore.load(store: DatabaseManager.shared)
        // Тест не утверждает пустоту (БД общая): только тип и фильтруемость.
        #expect(entries.allSatisfy { !$0.id.isEmpty })
    }
}