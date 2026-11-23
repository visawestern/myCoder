import Foundation
import Testing
@testable import myCoder

/// Покрытие `DatabaseBridge+Navigator`: оконная навигация по длинной истории
/// чата — `loadNavigatorIndex` (нумерация user-сообщений всей сессии),
/// `userMessageCountBefore`, `loadMessageWindow` (окно вокруг сообщения:
/// крайние позиции, clamp'ы, неизвестное сообщение), `loadOlderPage`/
/// `loadNewerPage` (страницы + hasMore на всех краях) и computed-свойства
/// `MessageWindow`.
///
/// БД — изолированная тестовая (SwiftPM-домен), сессия и сообщения сеются
/// через `DatabaseBridge`.
@MainActor
@Suite("DatabaseBridge — навигатор по истории", .serialized)
struct DatabaseBridgeNavigatorTests {

    /// Сессия с `count` сообщениями (user/assistant поочерёдно).
    /// Возвращает (sessionId, ids в порядке от старого к новому).
    @discardableResult
    private func seedSession(count: Int, title: String = "Nav chat") -> (id: String, ids: [String]) {
        let state = AppState(defaults: UserDefaults(suiteName: "nav-\(UUID().uuidString)")!)
        let session = state.createStandaloneSession(title: title)
        var ids: [String] = []
        for i in 0..<count {
            let id = "nav-m\(i)"
            var message = Message(
                id: id,
                role: i % 2 == 0 ? .user : .assistant,
                content: "сообщение \(i)")
            message.isFinished = true
            DatabaseBridge.shared.saveMessage(message, sessionId: session.id)
            ids.append(id)
        }
        return (session.id, ids)
    }

    // MARK: - loadNavigatorIndex

    @Test("loadNavigatorIndex: нумерация user-сообщений всей сессии")
    func navigatorIndex() {
        let (sessionID, ids) = seedSession(count: 6)
        let entries = DatabaseBridge.shared.loadNavigatorIndex(sessionId: sessionID)
        // 6 сообщений, user-роль у каждого второго (0,2,4).
        #expect(entries.count == 3)
        // Ordinal — номер user-сообщения по порядку.
        #expect(entries.map(\.ordinal) == [1, 2, 3])
        // Preview — начало текста (лёгкий индекс).
        #expect((entries.first?.preview ?? "").contains("сообщение 0"))
        // Неизвестная сессия — пусто.
        #expect(DatabaseBridge.shared.loadNavigatorIndex(sessionId: "unknown").isEmpty)
    }

    @Test("userMessageCountBefore: счёт До позиции (0/середина/вне)")
    func userMessageCount() {
        let (sessionID, _) = seedSession(count: 6)
        #expect(DatabaseBridge.shared.userMessageCountBefore(sessionId: sessionID, index: 0) == 0)
        #expect(DatabaseBridge.shared.userMessageCountBefore(sessionId: sessionID, index: 4) == 2)
        #expect(DatabaseBridge.shared.userMessageCountBefore(sessionId: sessionID, index: 999) == 3)
        // Неизвестная сессия — 0 (try? guard).
        #expect(DatabaseBridge.shared.userMessageCountBefore(sessionId: "unknown", index: 3) == 0)
    }

    // MARK: - loadMessageWindow

    @Test("loadMessageWindow: цель в середине — окно + позиции")
    func messageWindowMiddle() throws {
        let (sessionID, ids) = seedSession(count: 6)
        let window = DatabaseBridge.shared.loadMessageWindow(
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
        let (sessionID, ids) = seedSession(count: 6)
        // Первое сообщение: нетolder.
        let first = try #require(DatabaseBridge.shared.loadMessageWindow(
            sessionId: sessionID, messageID: ids[0], before: 3, after: 2))
        #expect(first.startIndex == 0)
        #expect(first.hasOlder == false)
        #expect(first.hasNewer == true)
        // Последнее: нет newer, clamp after=0.
        let last = try #require(DatabaseBridge.shared.loadMessageWindow(
            sessionId: sessionID, messageID: ids[5], before: 2, after: 0))
        #expect(last.hasNewer == false)
        #expect(last.hasOlder == true)
        #expect(last.messages.count == 3)
        // Отрицательные before/after → clamp в max(0).
        let negative = try #require(DatabaseBridge.shared.loadMessageWindow(
            sessionId: sessionID, messageID: ids[2], before: -5, after: -5))
        #expect(negative.messages.count == 1)
        #expect(negative.startIndex == 2)
    }

    @Test("loadMessageWindow: неизвестное сообщение и пустая сессия — nil")
    func messageWindowNil() {
        let (sessionID, _) = seedSession(count: 3)
        #expect(DatabaseBridge.shared.loadMessageWindow(
            sessionId: sessionID, messageID: "no-such-message", before: 1, after: 1) == nil)
        #expect(DatabaseBridge.shared.loadMessageWindow(
            sessionId: "unknown-session", messageID: "x", before: 1, after: 1) == nil)
    }

    // MARK: - loadOlderPage / loadNewerPage

    @Test("loadOlderPage: середина, начало, pageSize 0 и отрицательный индекс")
    func olderPageEdges() {
        let (sessionID, _) = seedSession(count: 6)
        // Середина: 2 старых страницы; offset = 4-2 = 2 > 0 → older'а ещё есть.
        let mid = DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 2)
        #expect(mid.messages.count == 2)
        #expect(mid.hasMore == true)
        // Страница размером ровно в остаток: offset = 4-3 = 1 → тоже есть.
        let shifted = DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 3)
        #expect(shifted.messages.count == 3)
        #expect(shifted.hasMore == true)
        // Страница размером во всё: offset = 0 → older'а точно нет.
        let rest = DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 10)
        #expect(rest.messages.count == 4)
        #expect(rest.hasMore == false)
        // Начало: нечего грузить.
        #expect(DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 0, pageSize: 5).messages.isEmpty)
        // pageSize 0 — пусто.
        #expect(DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 4, pageSize: 0).messages.isEmpty)
        // Отрицательный индекс → clamp к 0 → пусто.
        #expect(DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: -7, pageSize: 5).messages.isEmpty)
    }

    @Test("loadNewerPage: середина, конец, pageSize 0")
    func newerPageEdges() {
        let (sessionID, _) = seedSession(count: 6)
        let mid = DatabaseBridge.shared.loadNewerPage(
            sessionId: sessionID, afterIndex: 1, pageSize: 2)
        #expect(mid.messages.count == 2)
        #expect(mid.hasMore == true)
        // Конец: start == total → пусто.
        let end = DatabaseBridge.shared.loadNewerPage(
            sessionId: sessionID, afterIndex: 6, pageSize: 5)
        #expect(end.messages.isEmpty)
        #expect(end.hasMore == false)
        // За концом (start > total) — пусто.
        #expect(DatabaseBridge.shared.loadNewerPage(
            sessionId: sessionID, afterIndex: 99, pageSize: 5).messages.isEmpty)
        // pageSize 0 — пусто.
        #expect(DatabaseBridge.shared.loadNewerPage(
            sessionId: sessionID, afterIndex: 1, pageSize: 0).messages.isEmpty)
        // Отрицательный afterIndex → clamp к 0.
        let clamped = DatabaseBridge.shared.loadNewerPage(
            sessionId: sessionID, afterIndex: -3, pageSize: 2)
        #expect(clamped.messages.count == 2)
        #expect(clamped.hasMore == true)
    }

    @Test("loadOlderPage/loadNewerPage: пустая сессия — пустые страницы")
    func pagesOnEmptySession() {
        let (sessionID, _) = seedSession(count: 0)
        let older = DatabaseBridge.shared.loadOlderPage(
            sessionId: sessionID, beforeIndex: 3, pageSize: 5)
        #expect(older.messages.isEmpty)
        #expect(older.hasMore == false)
        let newer = DatabaseBridge.shared.loadNewerPage(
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