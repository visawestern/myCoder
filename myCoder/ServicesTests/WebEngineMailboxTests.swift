import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.2: ход веб-чата идёт через общий `TurnEngine`; движок и
/// водитель обмениваются запросами через почтовый ящик. Каждый запрос
/// получает ровно один ответ, закрытие ящика не подвешивает движок, а
/// вызовы из ответа страницы исполняются по одному разу.
@MainActor
@Suite("Ход веб-чата через движок (2.2)")
struct WebEngineMailboxTests {
    @Test("Закрытый ящик сразу отвечает отказом, ждущий запрос тоже получает отказ")
    func closeAbortsWaitingAndLaterRequests() async {
        let mailbox = WebEngineMailbox()
        let waiting = Task { await mailbox.ask { .step(id: $0, message: nil) } }
        // Дожидаемся, пока запрос дойдёт до очереди, и закрываем ящик.
        var iterator = mailbox.requests.makeAsyncIterator()
        guard case .step = await iterator.next() else {
            Issue.record("запрос шага не дошёл до водителя")
            return
        }
        mailbox.close()
        guard case .aborted = await waiting.value else {
            Issue.record("ждущий запрос не получил отказ")
            return
        }
        guard case .aborted = await mailbox.ask({ .step(id: $0, message: nil) }) else {
            Issue.record("запрос после закрытия не получил отказ")
            return
        }
    }


}
