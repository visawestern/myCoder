import Foundation
import Testing
@testable import MyCoderCore

/// Живой дефект 2026-12-05: в новом чате с двумя сообщениями над первым
/// сообщением висела кнопка «Загрузка старых сообщений», хотя выше ничего
/// нет. Флаг `hasMoreMessages` по умолчанию `true` и никогда не сверялся с
/// реальным индексом первой строки.
///
/// Теперь позиция первой загруженной строки в сессии — источник правды:
/// индекс 0 означает «это первое сообщение чата», всё, что выше, грузить
/// нечего. Серверные ленты без локального индекса по-прежнему решает флаг
/// пагинации.
@Suite("Chat history window — индекс первой строки")
struct ChatHistoryWindowLogicTests {

    @Test("Первое сообщение нового чата: индекс 0, выше ничего нет")
    func firstMessageOfNewChat() {
        let index = ChatHistoryWindowLogic.firstRowIndexAfterAppend(
            storedCountBeforeAppend: 0
        )
        #expect(index == 0)
        #expect(!ChatHistoryWindowLogic.hasOlderMessages(
            windowStart: index,
            fallback: true
        ), "Флаг по умолчанию true не должен показывать загрузку над первым сообщением")
    }

    @Test("Живое сообщение поверх сохранённой истории знает свой индекс")
    func appendAfterStoredHistory() {
        let index = ChatHistoryWindowLogic.firstRowIndexAfterAppend(
            storedCountBeforeAppend: 7
        )
        #expect(index == 7)
        #expect(ChatHistoryWindowLogic.hasOlderMessages(
            windowStart: index,
            fallback: false
        ))
    }

    @Test("Неизвестный индекс: решает серверный флаг пагинации")
    func unknownIndexFallsBackToServerFlag() {
        #expect(ChatHistoryWindowLogic.hasOlderMessages(
            windowStart: nil,
            fallback: true
        ))
        #expect(!ChatHistoryWindowLogic.hasOlderMessages(
            windowStart: nil,
            fallback: false
        ))
    }

    @Test("Отрицательное число сохранённых строк не ломает индекс")
    func negativeStoredCountClampsToZero() {
        #expect(ChatHistoryWindowLogic.firstRowIndexAfterAppend(
            storedCountBeforeAppend: -3
        ) == 0)
    }
}
