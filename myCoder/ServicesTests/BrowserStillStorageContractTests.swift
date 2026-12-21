import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Synthetic input for the 7.6 storage contract only: no page is loaded,
/// captured or attached by this suite. The image bytes are generated RGB
/// pixels, never a browser/user page. No new application format is assumed.
@MainActor
@Suite("7.6 · Synthetic image persistence and scoped history hydration", .timeLimit(.minutes(1)))
struct BrowserStillStorageContractTests {
    private static let a = "fixture-chat-a"
    private static let b = "fixture-chat-b"
    private static let aRow = "fixture-stills-a"
    private static let bRow = "fixture-stills-b"
    private static let a1 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQTTkBAAIbAVr5wGV1AAAAAElFTkSuQmCC"
    private static let a2 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOIluADAAFTAILlgRP9AAAAAElFTkSuQmCC"
    private static let b1 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNoPeEPAANyAZ3+sHrrAAAAAElFTkSuQmCC"

    @Test("Reopened SQLite keeps ordered stills, light history and exact visible chat ownership")
    func scopedReopenedImageParts() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("synthetic-stills-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let path = scratch.appendingPathComponent("fixture.sqlite")
        try seed(path: path)

        let database = DatabaseManager.createInMemory()
        let connection = try Connection(path.path)
        database.db = connection
        defer { database.db = nil }
        let owner = DatabaseBridge(db: database, projectHomeDirectory: scratch)
        let foreignBridge = DatabaseBridge(db: DatabaseManager.createInMemory(), projectHomeDirectory: scratch)
        let store = MessageStore(bridge: owner)
        let priorWrites = connection.totalChanges

        store.loadFromDatabase(sessionId: Self.a)
        let aBefore = try #require(store.messages.first)
        #expect(aBefore.id == Self.aRow)
        #expect(MessageDisplayLogic.hasImageParts(aBefore))
        #expect(MessageDisplayLogic.imagesForDisplay(aBefore).isEmpty)
        let visitA = store.partsHydrationVisitID
        store.loadFromDatabase(sessionId: Self.b)
        store.hydrateVisibleMessageParts(messageID: Self.aRow, sessionID: Self.a, visitID: visitA, ownedBy: owner)
        let bBefore = try #require(store.messages.first)
        #expect(bBefore.id == Self.bRow)
        #expect(MessageDisplayLogic.imagesForDisplay(bBefore).isEmpty)
        hydrate(store, owner: owner, chat: Self.b, row: Self.bRow)
        try assertDisplayed([Self.b1], in: store)

        store.loadFromDatabase(sessionId: Self.a)
        hydrate(store, owner: foreignBridge, chat: Self.a, row: Self.aRow)
        let aAfterForeignOwner = try #require(store.messages.first)
        #expect(MessageDisplayLogic.imagesForDisplay(aAfterForeignOwner).isEmpty)
        hydrate(store, owner: owner, chat: Self.a, row: Self.aRow)
        try assertDisplayed([Self.a1, Self.a2], in: store)
        #expect(connection.totalChanges == priorWrites, "presentation-only hydration must not re-save capture bytes")

        let stored = try database.getMessagePartsFull(messageIds: [Self.aRow], ownedBySession: Self.a)
        #expect(stored[Self.aRow]?.map(\.content) ==
                [Optional("image/png|" + Self.a1), Optional("image/png|" + Self.a2)])
    }

    private func seed(path: URL) throws {
        let template = DatabaseManager.createInMemory()
        let connection = try #require(template.db)
        try connection.run("VACUUM INTO ?", path.path)
        let writer = DatabaseManager.createInMemory()
        writer.db = try Connection(path.path)
        defer { writer.db = nil }
        let bridge = DatabaseBridge(db: writer, projectHomeDirectory: path.deletingLastPathComponent())
        for (chat, message, stills) in [(Self.a, Self.aRow, [Self.a1, Self.a2]), (Self.b, Self.bRow, [Self.b1])] {
            bridge.createSession(id: chat, projectId: ChatSession.standaloneProjectKey, title: "Fixture", directory: "")
            let notice = Message(id: message, role: .system, content: "Synthetic stills",
                                 parts: stills.map { .image(base64: $0, mimeType: "image/png") },
                                 isFinished: true)
            try #require(bridge.saveMessageReportingFailure(notice, sessionId: chat))
        }
    }

    private func hydrate(_ store: MessageStore, owner: DatabaseBridge, chat: String, row: String) {
        store.hydrateVisibleMessageParts(messageID: row, sessionID: chat,
                                         visitID: store.partsHydrationVisitID, ownedBy: owner)
    }

    private func assertDisplayed(_ expected: [String], in store: MessageStore) throws {
        let message = try #require(store.messages.first)
        let images = MessageDisplayLogic.imagesForDisplay(message)
        #expect(images.map(\.base64) == expected)
        #expect(images.map(\.mimeType) == Array(repeating: "image/png", count: expected.count))
        #expect(message.role == .system)
    }
}
