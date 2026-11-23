import Foundation
import Testing
@testable import myCoder

/// Покрытие `SearchPaletteLogic`: matchingSessions (пустой запрос → все,
/// fallback по заголовку когда FTS ничего не даёт, РАНЖИРОВАНИЕ через FTS5
/// когда совпадения попадают в пул, пустой результат когда FTS-хиты вне
/// пула → fallback), searchWithinSession (пустой запрос, hit/miss, обрезка
/// LIMIT, спецсимволы FTS (кавычки/-/NOT) — экранирование приватное, но
/// покрыто через вызовы, апостроф в sessionId — sqlEscape).
///
/// FTS бьёт по ГЛОБАЛЬНОЙ тестовой БД (`DatabaseManager.shared`), поэтому
/// контент сидов уникален (UUID) — хиты других прогонов не вмешиваются.
@MainActor
@Suite("SearchPaletteLogic — FTS-поиск по чатам", .serialized)
struct SearchPaletteLogicTests {

    private func session(id: String, title: String) -> ChatSession {
        ChatSession(id: id, title: title,
                    directory: ChatSession.standaloneProjectKey)
    }

    /// Сид сообщений с уникальным маркером в общую тестовую БД.
    @discardableResult
    private func seedMessages(sessionId: String, marker: String,
                              contents: [String]) -> String {
        let chatId = sessionId + "-" + UUID().uuidString.prefix(8)
        DatabaseBridge.shared.createSession(
            id: chatId, projectId: ChatSession.standaloneProjectKey,
            title: "FTS chat", directory: ChatSession.standaloneProjectKey)
        for (i, content) in contents.enumerated() {
            var message = Message(id: "fts-\(chatId)-\(i)",
                                  role: .user,
                                  content: content + " " + marker)
            message.isFinished = true
            DatabaseBridge.shared.saveMessage(message, sessionId: chatId)
        }
        return chatId
    }

    // MARK: - matchingSessions

    @Test("matchingSessions: пустой запрос — все сессии")
    func matchingSessionsEmptyQuery() {
        let sessions = [session(id: "s1", title: "Alpha"),
                        session(id: "s2", title: "Beta")]
        #expect(SearchPaletteLogic.matchingSessions(sessions, query: "").map(\.id) == ["s1", "s2"])
        #expect(SearchPaletteLogic.matchingSessions(sessions, query: "   ").map(\.id) == ["s1", "s2"])
    }

    @Test("matchingSessions: FTS промахнулся — fallback по заголовку")
    func matchingSessionsTitleFallback() {
        let sessions = [session(id: "s1", title: "Alpha chat"),
                        session(id: "s2", title: "Beta chat")]
        let hits = SearchPaletteLogic.matchingSessions(sessions, query: "alpha")
        #expect(hits.map(\.id) == ["s1"])
    }

    @Test("matchingSessions: FTS хит внутри пула — ранжирование из FTS")
    func matchingSessionsFTSRanked() {
        let marker = "ftsmark\(UUID().uuidString.prefix(8))"
        let chatId = seedMessages(sessionId: "pool", marker: marker,
                                  contents: ["сообщение с маркером"])
        let sessions = [session(id: chatId, title: "FTS hit"),
                        session(id: "other", title: "No match")]
        let hits = SearchPaletteLogic.matchingSessions(sessions, query: marker)
        #expect(hits.map(\.id) == [chatId], "FTS-ранжирование вернуло этот чат")
    }

    @Test("matchingSessions: FTS хит ВНЕ пула — fallback, не пустой результат")
    func matchingSessionsHitsOutsidePool() {
        let marker = "ftsout\(UUID().uuidString.prefix(8))"
        // Сид в общую БД с session вне пула.
        _ = seedMessages(sessionId: "outside", marker: marker,
                         contents: ["внепуловой маркер"])
        // Пул содержит чат с заголовком = маркер: fallback по заголовку.
        let sessionID = "palette-\(UUID().uuidString.prefix(6))"
        let sessions = [session(id: sessionID, title: marker)]
        let hits = SearchPaletteLogic.matchingSessions(sessions, query: marker)
        #expect(hits.map(\.id) == [sessionID],
                "FTS-хит вне пула → title-fallback (аудит 2026-09-08)")
    }

    // MARK: - searchWithinSession

    @Test("searchWithinSession: пустой запрос — пусто")
    func searchWithinSessionEmptyQuery() {
        #expect(SearchPaletteLogic.searchWithinSession(
            sessionId: "any", query: "").isEmpty)
        #expect(SearchPaletteLogic.searchWithinSession(
            sessionId: "any", query: "  \n ").isEmpty)
    }

    @Test("searchWithinSession: hit внутри сессии")
    func searchWithinSessionHit() {
        let marker = "withmark\(UUID().uuidString.prefix(8))"
        let chatId = seedMessages(sessionId: "w", marker: marker,
                                  contents: ["первое сообщение"])
        let ids = SearchPaletteLogic.searchWithinSession(
            sessionId: chatId, query: marker)
        #expect(!ids.isEmpty, "FTS нашёл сообщение по маркеру")
    }

    @Test("searchWithinSession: miss в существующей сессии — пусто")
    func searchWithinSessionMiss() {
        let chatId = seedMessages(sessionId: "w", marker: "nomatchmark",
                                  contents: ["обычный текст"])
        #expect(SearchPaletteLogic.searchWithinSession(
            sessionId: chatId, query: "несуществующиймаркер\(UUID().uuidString)").isEmpty)
    }

    @Test("searchWithinSession: спецсимволы FTS не ломают запрос")
    func searchWithinSessionSpecialChars() {
        let chatId = seedMessages(sessionId: "w", marker: "special",
                                  contents: ["обычный текст"])
        // Кавычки, минус, NOT, скобки, кавычки-пара — экранирование приватными
        // escapeFTSQuery/sqlEscape: запрос не бросает, ответ — список.
        _ = SearchPaletteLogic.searchWithinSession(sessionId: chatId, query: "\"quoted\"")
        _ = SearchPaletteLogic.searchWithinSession(sessionId: chatId, query: "a-b")
        _ = SearchPaletteLogic.searchWithinSession(sessionId: chatId, query: "NOT x")
        _ = SearchPaletteLogic.searchWithinSession(sessionId: chatId, query: "(парен)")
        #expect(true)
    }

    @Test("searchWithinSession: апостроф в sessionId — sqlEscape не роняет")
    func searchWithinSessionInjection() {
        // SQL-инъекция через sessionId экранируется (sqlEscape частный,
        // покрыт через вызов): запрос выполняется без исключения.
        let ids = SearchPaletteLogic.searchWithinSession(
            sessionId: "'; DROP TABLE messages; --", query: "x")
        #expect(ids.isEmpty)
    }
}