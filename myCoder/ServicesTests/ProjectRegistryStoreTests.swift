import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Реестр проектов на отдельной SQLite-связи :memory: для каждого сценария.
/// Тесты не оставляют записей в общем реестре процесса.
@Suite("ProjectRegistryStore — изолированные реестры в БД")
struct ProjectRegistryStoreTests {

    private func uniquePath(_ label: String) -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-registry-\(label)-\(UUID().uuidString)").path
    }

    @Test("register/load: регистрация и чтение реестра")
    func registerAndLoad() throws {
        let store = DatabaseManager.createInMemory()
        let path = uniquePath("reg")
        let expectedID = ProjectIdentityLogic.projectID(for: path)

        try ProjectRegistryStore.register(path: path, name: "Registry Test", store: store)

        let entries = ProjectRegistryStore.load(store: store)
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.id == expectedID)
        #expect(entry.name == "Registry Test")
        #expect(entry.path == expectedID)
        #expect(!entry.isArchived)
    }

    @Test("register: повторная регистрация — upsert, не дубль")
    func registerTwice() throws {
        let store = DatabaseManager.createInMemory()
        let path = uniquePath("upsert")
        let expectedID = ProjectIdentityLogic.projectID(for: path)

        try ProjectRegistryStore.register(path: path, name: "First", store: store)
        try ProjectRegistryStore.register(path: path, name: "Second", store: store)

        let entries = ProjectRegistryStore.load(store: store)
        #expect(entries.count == 1)
        #expect(entries.first?.id == expectedID)
        #expect(entries.first?.name == "Second")
    }

    @Test("load: пустой реестр действительно пуст")
    func loadWithoutEntries() throws {
        let store = DatabaseManager.createInMemory()
        // load() восстанавливается после ошибки чтения пустым массивом.
        // Отдельно проверяем, что запрос к таблице действительно выполнен.
        #expect(try store.getAllProjects().isEmpty)
        #expect(ProjectRegistryStore.load(store: store).isEmpty)
    }

    @Test("один путь в двух БД не перезаписывает соседний реестр")
    func samePathInIndependentStores() throws {
        let left = DatabaseManager.createInMemory()
        let right = DatabaseManager.createInMemory()
        let path = uniquePath("shared-path")

        try ProjectRegistryStore.register(path: path, name: "Left", store: left)
        #expect(try right.getAllProjects().isEmpty)
        #expect(ProjectRegistryStore.load(store: right).isEmpty)
        try ProjectRegistryStore.register(path: path, name: "Right", store: right)

        let leftRows = ProjectRegistryStore.load(store: left)
        let rightRows = ProjectRegistryStore.load(store: right)
        #expect(leftRows.map(\.id) == [ProjectIdentityLogic.projectID(for: path)])
        #expect(rightRows.map(\.id) == leftRows.map(\.id))
        #expect(leftRows.map(\.name) == ["Left"])
        #expect(rightRows.map(\.name) == ["Right"])
    }
}
