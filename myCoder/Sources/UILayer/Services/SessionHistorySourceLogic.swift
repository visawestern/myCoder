import Foundation

/// Откуда грузить историю чата при открытии.
package enum SessionHistorySourceLogic {

    /// Спрашивать ли сервер об истории чата.
    ///
    /// - Input: `sessionID` — id чата; `serverConnected` — жив ли сервер.
    /// - Output: true только для чата сервера при живом сервере.
    /// - What: локальные чаты создаются с UUID-id (`AppState+Sessions`),
    ///   серверные получают id сервера (`ses_…`). Для локального чата
    ///   сетевой запрос всегда возвращал пусто, но открытие ждало его ответа
    ///   и только потом читало локальную БД.
    /// - Dependencies: нет.
    package static func asksServer(sessionID: String, serverConnected: Bool) -> Bool {
        guard serverConnected else { return false }
        return UUID(uuidString: sessionID) == nil
    }
}
