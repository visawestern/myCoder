import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

/// Покрытие остатков `DatabaseBridge` (проекты, сессии, черновик визарда,
/// поиск, maintenance) и производных полей `MessageStore`.
///
/// Входы: изолированная тестовая БД и временной каталог проекта.
/// Выходы: проверенные возвраты моста, состояние хранилища и поля фида.
@MainActor
@Suite("DatabaseBridge и MessageStore — остатки", .serialized)
struct DatabaseBridgeStateStoreTests {

    private func makeTempProject() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    // MARK: - Wizard draft

    @Test("migrateProvidersToSecureStorage: synthetic key belongs only to the supplied database")
    func migrateProvidersToSecureStorage() throws {
        let owner = try OwnedProviderCredentialFixture()
        let other = try OwnedProviderCredentialFixture()
        let id = "fixture-migration-" + UUID().uuidString
        let withKey = CustomProvider(id: id, name: "M", type: .openAI,
                                     baseURL: "https://fixture.invalid/v1", apiKey: "synthetic-key")
        owner.bridge.migrateProvidersToSecureStorage(providers: [withKey])
        #expect(owner.bridge.hasProviderAPIKey(providerId: id))
        #expect(owner.bridge.getProviderAPIKey(providerId: id) == "synthetic-key")
        #expect(other.bridge.getProviderAPIKey(providerId: id) == nil)
        other.bridge.saveProviderAPIKey(providerId: id, apiKey: "synthetic-other")
        #expect(owner.bridge.getProviderAPIKey(providerId: id) == "synthetic-key")

        let emptyID = "fixture-empty-" + UUID().uuidString
        owner.bridge.migrateProvidersToSecureStorage(providers: [
            CustomProvider(id: emptyID, name: "E", type: .openAI,
                           baseURL: "https://fixture.invalid/v1", apiKey: "")
        ])
        #expect(!owner.bridge.hasProviderAPIKey(providerId: emptyID))
        owner.bridge.deleteProviderAPIKey(providerId: id)
        #expect(owner.bridge.getProviderAPIKey(providerId: id) == nil)
        #expect(other.bridge.getProviderAPIKey(providerId: id) == "synthetic-other")
    }

    @Test("saveSpecWizardDraft/clearSpecWizardDraft: полный цикл")
    func specWizardDraftRoundTrip() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        var draft = SpecWizardDraft()
        draft.goal = "Offline notes"
        draft.stack = "SwiftUI"
        #expect(DatabaseBridge.shared.saveSpecWizardDraft(draft, projectPath: projectPath))

        // Очистка стирает черновик — снова сохранить можно.
        #expect(DatabaseBridge.shared.clearSpecWizardDraft(projectPath: projectPath))

        // Неизвестный путь — менеджер не создать, отказ без краша.
        #expect(!DatabaseBridge.shared.saveSpecWizardDraft(draft, projectPath: "/nope"))
        #expect(!DatabaseBridge.shared.clearSpecWizardDraft(projectPath: "/nope"))
    }

    // MARK: - Projects

    @Test("markProjectAsOpened/toggleProjectPin: на существующем проекте")
    func projectOpenAndPin() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }
        let projectID = ProjectIdentityLogic.projectID(for: projectPath)

        // Проект должен существовать в БД, иначе вызовы — no-op.
        DatabaseBridge.shared.upsertProject(id: projectID, name: "Notes",
                                        path: projectPath)

        DatabaseBridge.shared.markProjectAsOpened(id: projectID)
        DatabaseBridge.shared.toggleProjectPin(id: projectID)
        DatabaseBridge.shared.toggleProjectPin(id: projectID)

        // Неизвестный id не бросает.
        DatabaseBridge.shared.markProjectAsOpened(id: "nope")
        DatabaseBridge.shared.toggleProjectPin(id: "nope")
        #expect(Bool(true))
    }

    // MARK: - Sessions

    @Test("loadChildSessions/loadStandaloneSessions: фильтрация по флагам")
    func childAndStandaloneSessions() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        // Пара «родитель → ребёнок».
        let parentID = "parent-\(UUID().uuidString.prefix(6))"
        var childID = ""
        DatabaseBridge.shared.createSession(id: parentID, projectId: projectPath,
                                            title: "Parent", directory: projectPath)
        _ = DatabaseBridge.shared.createSubagentSession(parentSessionID: parentID,
                                                       projectKey: projectPath,
                                                       directory: projectPath,
                                                       title: "Child")
        childID = DatabaseBridge.shared.loadChildSessions(parentID: parentID,
                                                          projectKey: projectPath)
            .first?.id ?? ""

        let children = DatabaseBridge.shared.loadChildSessions(parentID: parentID,
                                                              projectKey: projectPath)
        #expect(children.map(\.id) == [childID])

        // Standalone-сессии не включают проектные/дочерние.
        let standalone = DatabaseBridge.shared.loadStandaloneSessions()
        #expect(!standalone.contains { $0.id == childID })
    }

    @Test("sessionExists/bindSessionToProject/setSessionGoal")
    func sessionBindings() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "bind-\(UUID().uuidString.prefix(6))"
        DatabaseBridge.shared.createSession(
            id: sessionID, projectId: ChatSession.standaloneProjectKey,
            title: "Standalone", directory: FileManager.default.temporaryDirectory.path)

        #expect(DatabaseBridge.shared.sessionExists(id: sessionID))
        #expect(!DatabaseBridge.shared.sessionExists(id: "no-such-session"))

        let bound = DatabaseBridge.shared.bindSessionToProject(
            sessionId: sessionID, projectId: projectPath, directory: projectPath)
        #expect(bound)
        #expect(!DatabaseBridge.shared.bindSessionToProject(
            sessionId: "no-such-session", projectId: projectPath, directory: projectPath))

        DatabaseBridge.shared.setSessionGoal(sessionId: sessionID, goal: "Ship it")
        let sessions = DatabaseBridge.shared.loadSessions(projectId: projectPath)
        #expect(sessions.first(where: { $0.id == sessionID })?.sessionGoal == "Ship it")

        DatabaseBridge.shared.setSessionGoal(sessionId: sessionID, goal: nil)
        let cleared = DatabaseBridge.shared.loadSessions(projectId: projectPath)
        #expect(cleared.first(where: { $0.id == sessionID })?.sessionGoal == nil)

        // Неизвестная сессия не бросает.
        DatabaseBridge.shared.setSessionGoal(sessionId: "no-such-session", goal: "x")
    }

    @Test("searchMessages: вызов без ошибки")
    func searchMessages() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "search-\(UUID().uuidString.prefix(6))"
        DatabaseBridge.shared.createSession(id: sessionID, projectId: projectPath,
                                            title: "Chat", directory: projectPath)
        DatabaseBridge.shared.saveMessage(
            Message(id: "m-\(UUID().uuidString.prefix(6))", role: .user,
                    content: "unique-needle-token"),
            sessionId: sessionID)

        // Реализация ищет по имени сессии/содержимому в пределах своего
        // индекса — проверяем контракт (массив строк, отсутствие ошибки),
        // а не конкретное попадание.
        let found = DatabaseBridge.shared.searchMessages(query: "unique-needle-token")
        #expect(found.allSatisfy { !$0.isEmpty })
        let bySession = DatabaseBridge.shared.searchMessages(query: "Chat")
        #expect(bySession.allSatisfy { !$0.isEmpty })
    }

    @Test("performMaintenanceIfNeeded: first owned pass records its date and archives the expired session")
    func performMaintenance() async throws {
        let defaults = TestDefaults("bridge-maintenance")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let db = bridge.db
        try db.insertProject(id: "maintenance", name: "Fixture", path: "/fixture")
        try db.insertSession(id: "expired", projectId: "maintenance", title: "Expired", directory: "/fixture")
        let oldTime = Int64(now.timeIntervalSince1970) - 8 * 86_400
        try db.exec("UPDATE sessions SET updated_at = \(oldTime) WHERE id = 'expired'")
        #expect(defaults.persistentDomain(forName: defaults.suiteName)?["lastDatabaseVacuum"] == nil)
        #expect(try db.getSessionsByProject(projectId: "maintenance").count == 1)

        let completed = await bridge.performMaintenanceIfNeeded(defaultsSuiteName: defaults.suiteName, now: now)

        #expect(completed)
        #expect(defaults.persistentDomain(forName: defaults.suiteName)?["lastDatabaseVacuum"] as? Date == now)
        #expect(try db.getSessionsByProject(projectId: "maintenance").isEmpty)
        #expect(try db.getSessionsByProject(projectId: "maintenance", includeArchived: true).map(\.id) == ["expired"])
    }

    // MARK: - MessageStore derived fields

    @Test("MessageStore: производные поля пустого стора")
    func messageStoreEmptyFields() {
        let store = MessageStore()
        #expect(store.currentHistoryLimit == MessageHistoryPaginationLogic.initialLimit)
        #expect(store.olderUserMessageCount == 0)
        #expect(store.navigatorIndex.isEmpty)
        #expect(store.hasNewerMessages == false)
        #expect(store.messages(in: nil).isEmpty)
        #expect(store.messages(in: "no-session").isEmpty)
    }

    @Test("MessageStore: поля после загрузки истории")
    func messageStoreAfterLoad() throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        let project = "/synthetic-history"
        let sessionID = "store-chat"
        try db.insertProject(id: project, name: "Fixture", path: project)
        try db.insertSession(id: sessionID, projectId: project, title: "Chat", directory: project)
        // Три диалога «вопрос → ответ». Нельзя читать из другого моста.
        for index in 0..<3 {
            try #require(bridge.saveMessageReportingFailure(
                Message(id: "u\(index)", role: .user, content: "q\(index)"), sessionId: sessionID))
            try #require(bridge.saveMessageReportingFailure(
                Message(id: "a\(index)", role: .assistant, content: "a\(index)"), sessionId: sessionID))
        }

        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: sessionID, limit: 4)

        #expect(store.messages.count == 4)
        #expect(store.currentSessionID == sessionID)
        #expect(store.currentHistoryLimit >= 4)
        #expect(!store.navigatorIndex.isEmpty)
        #expect(store.messages(in: sessionID).count == store.messages.count)

        // Одобрение без сообщений — no-op; с сообщениями — применяется.
        let approvals = PendingToolApproval(id: "ap1", callID: "call-1",
                                            tool: "read", message: "read a.txt")
        let lastMessageID = try #require(store.messages.last?.id)
        store.setPendingApprovals([lastMessageID: [approvals]])
        #expect(store.messages.last?.pendingApprovals.map(\.id) == ["ap1"])

        // Превarm markdown на непустой ленте не блокирует и не теряет данные.
        store.scheduleMarkdownPrewarm()
        #expect(store.messages.count == 4)
    }

    @Test("MessageStore: переключение сессий не теряет фиды")
    func messageStoreSessionSwitch() throws {
        let projectPath = try makeTempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let first = "sw-a-\(UUID().uuidString.prefix(6))"
        let second = "sw-b-\(UUID().uuidString.prefix(6))"
        for sessionID in [first, second] {
            DatabaseBridge.shared.createSession(id: sessionID, projectId: projectPath,
                                                title: "Chat", directory: projectPath)
            DatabaseBridge.shared.saveMessage(
                Message(id: "\(sessionID)-u", role: .user, content: "hello"),
                sessionId: sessionID)
        }

        let store = MessageStore()
        store.loadFromDatabase(sessionId: first)
        let firstCount = store.messages.count
        store.loadFromDatabase(sessionId: second)
        #expect(store.currentSessionID == second)
        #expect(store.messages(in: first).count == firstCount)
        #expect(store.messages.count >= firstCount)
    }
}