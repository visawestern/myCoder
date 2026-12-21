import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `DatabaseBridge+Navigator`: оконная навигация по длинной истории
/// чата — `loadNavigatorIndex` (нумерация user-сообщений всей сессии),
/// `userMessageCountBefore`, `loadMessageWindow` (окно вокруг сообщения:
/// крайние позиции, clamp'ы, неизвестное сообщение), `loadOlderPage`/
/// `loadNewerPage` (страницы + hasMore на всех краях) и computed-свойства
/// `MessageWindow`.
///
/// Каждая сессия получает собственную БД в памяти, сообщения сеются
/// через `DatabaseBridge` с проверкой результата записи.
@MainActor
@Suite("DatabaseBridge — навигатор по истории", .serialized)
struct DatabaseBridgeNavigatorTests {

    /// Сессия с `count` сообщениями (user/assistant поочерёдно).
    /// Возвращает мост, id сессии и id сообщений от старого к новому.
    private func seedSession(count: Int) throws -> (DatabaseBridge, String, [String]) {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        let project = "/synthetic-navigator"
        let sessionID = "navigator-chat"
        try db.insertProject(id: project, name: "Fixture", path: project)
        try db.insertSession(id: sessionID, projectId: project, title: "Nav chat", directory: project)
        var ids: [String] = []
        for i in 0..<count {
            let id = "nav-m\(i)"
            var message = Message(
                id: id,
                role: i % 2 == 0 ? .user : .assistant,
                content: "сообщение \(i)")
            message.isFinished = true
            try #require(bridge.saveMessageReportingFailure(message, sessionId: sessionID))
            ids.append(id)
        }
        return (bridge, sessionID, ids)
    }

    // MARK: - loadNavigatorIndex

    @Test("loadNavigatorIndex: нумерация user-сообщений всей сессии")
    func navigatorIndex() throws {
        let (bridge, sessionID, _) = try seedSession(count: 6)
        let entries = bridge.loadNavigatorIndex(sessionId: sessionID)
        // 6 сообщений, user-роль у каждого второго (0,2,4).
        #expect(entries.count == 3)
        // Ordinal — номер user-сообщения по порядку.
        #expect(entries.map(\.ordinal) == [1, 2, 3])
        // Preview — начало текста (лёгкий индекс).
        #expect(entries.first?.preview.contains("сообщение 0") == true)
        // Неизвестная сессия — пусто.
        #expect(bridge.loadNavigatorIndex(sessionId: "unknown").isEmpty)
    }

    @Test("userMessageCountBefore: счёт До позиции (0/середина/вне)")
    func userMessageCount() throws {
        let (bridge, sessionID, _) = try seedSession(count: 6)
        #expect(bridge.userMessageCountBefore(sessionId: sessionID, index: 0) == 0)
        #expect(bridge.userMessageCountBefore(sessionId: sessionID, index: 4) == 2)
        #expect(bridge.userMessageCountBefore(sessionId: sessionID, index: 999) == 3)
        // Неизвестная сессия — 0 (try? guard).
        #expect(bridge.userMessageCountBefore(sessionId: "unknown", index: 3) == 0)
    }

    // MARK: - loadMessageWindow

    @Test("loadMessageWindow: цель в середине — окно + позиции")
    func messageWindowMiddle() throws {
        let (bridge, sessionID, ids) = try seedSession(count: 6)
        let window = bridge.loadMessageWindow(
            sessionId: sessionID, messageID: ids[3], before: 1, after: 1)
        let window2 = try #require(window)
        #expect(window2.startIndex == 2, "сдвиг на before: \(window2.startIndex)")
        #expect(window2.messages.count == 3)
        #expect(window2.totalCount == 6)
        #expect(window2.hasOlder == true)
        #expect(window2.hasNewer == true)
        #expect(window2.endIndex == 5)
    }

    @Test("loadMessageWindow: цель на краях и clamp'ы (before/after ≤ 0)")
    func messageWindowEdges() throws {
        let (bridge, sessionID, ids) = try seedSession(count: 6)
        // Первое сообщение: нетolder.
        let first = try #require(bridge.loadMessageWindow(
            sessionId: sessionID, messageID: ids[0], before: 3, after: 2))
        #expect(first.startIndex == 0)
        #expect(first.hasOlder == false)
        #expect(first.hasNewer == true)
        // Последнее: нет newer, clamp after=0.
        let last = try #require(bridge.loadMessageWindow(
            sessionId: sessionID, messageID: ids[5], before: 2, after: 0))
        #expect(last.hasNewer == false)
        #expect(last.hasOlder == true)
        #expect(last.messages.count == 3)
        // Отрицательные before/after → clamp в max(0).
        let negative = try #require(bridge.loadMessageWindow(
            sessionId: sessionID, messageID: ids[2], before: -5, after: -5))
        #expect(negative.messages.count == 1)
        #expect(negative.startIndex == 2)
    }

    @Test("loadMessageWindow: неизвестное сообщение и пустая сессия — nil")
    func messageWindowNil() throws {
        let (bridge, sessionID, _) = try seedSession(count: 3)
        #expect(bridge.loadMessageWindow(
            sessionId: sessionID, messageID: "no-such-message", before: 1, after: 1) == nil)
        #expect(bridge.loadMessageWindow(
            sessionId: "unknown-session", messageID: "x", before: 1, after: 1) == nil)
    }

    // MARK: - loadOlderPage / loadNewerPage

    @Test("loadOlderPage: середина, начало, pageSize 0 и отрицательный индекс")
    func olderPageEdges() throws {
        let (bridge, sessionID, _) = try seedSession(count: 6)
        // Середина: 2 старых страницы; offset = 4-2 = 2 > 0 → older'а ещё есть.
        let mid = bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 2)
        #expect(mid.messages.count == 2)
        #expect(mid.hasMore == true)
        // Страница размером ровно в остаток: offset = 4-3 = 1 → тоже есть.
        let shifted = bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 3)
        #expect(shifted.messages.count == 3)
        #expect(shifted.hasMore == true)
        // Страница размером во всё: offset = 0 → older'а точно нет.
        let rest = bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 10)
        #expect(rest.messages.count == 4)
        #expect(rest.hasMore == false)
        // Начало: нечего грузить.
        #expect(bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 0, pageSize: 5).messages.isEmpty)
        // pageSize 0 — пусто.
        #expect(bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 0).messages.isEmpty)
        // Отрицательный индекс → clamp к 0 → пусто.
        #expect(bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: -7, pageSize: 5).messages.isEmpty)
    }

    @Test("loadNewerPage: середина, конец, pageSize 0")
    func newerPageEdges() throws {
        let (bridge, sessionID, _) = try seedSession(count: 6)
        let mid = bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: 1, pageSize: 2)
        #expect(mid.messages.count == 2)
        #expect(mid.hasMore == true)
        // Конец: start == total → пусто.
        let end = bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: 6, pageSize: 5)
        #expect(end.messages.isEmpty)
        #expect(end.hasMore == false)
        // За концом (start > total) — пусто.
        #expect(bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: 99, pageSize: 5).messages.isEmpty)
        // pageSize 0 — пусто.
        #expect(bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: 1, pageSize: 0).messages.isEmpty)
        // Отрицательный afterIndex → clamp к 0.
        let clamped = bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: -3, pageSize: 2)
        #expect(clamped.messages.count == 2)
        #expect(clamped.hasMore == true)
    }

    @Test("loadOlderPage/loadNewerPage: пустая сессия — пустые страницы")
    func pagesOnEmptySession() throws {
        let (bridge, sessionID, _) = try seedSession(count: 0)
        let older = bridge.loadOlderPage(
            sessionId: sessionID, beforeIndex: 3, pageSize: 5)
        #expect(older.messages.isEmpty)
        #expect(older.hasMore == false)
        let newer = bridge.loadNewerPage(
            sessionId: sessionID, afterIndex: 0, pageSize: 5)
        #expect(newer.messages.isEmpty)
    }

    // MARK: - MessageWindow свойства

    @Test("MessageWindow: вычисляемые свойства позиций")
    func messageWindowProperties() {
        let messages = [
            Message(id: "w0", role: .user, content: "a"),
            Message(id: "w1", role: .assistant, content: "b")
        ]
        let window = MessageWindow(messages: messages, startIndex: 2, totalCount: 5)
        #expect(window.endIndex == 4)
        #expect(window.hasOlder == true)
        #expect(window.hasNewer == true)
        let head = MessageWindow(messages: messages, startIndex: 0, totalCount: 2)
        #expect(head.hasOlder == false)
        #expect(head.hasNewer == false, "конец == total")
    }
}