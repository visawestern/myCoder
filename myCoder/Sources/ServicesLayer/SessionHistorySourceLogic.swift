import Foundation

/// Откуда грузить историю чата при открытии.
package enum SessionHistorySourceLogic {

    /// An opening request uses one read route and one bounded initial page.
    package struct Opening {
        private let sessionID: String
        private let useServer: Bool

        package init(sessionID: String, serverConnected: Bool) {
            self.sessionID = sessionID
            useServer = SessionHistorySourceLogic.asksServer(sessionID: sessionID, serverConnected: serverConnected)
        }

        /// - Input: the live ownership check and the two readers for the captured chat.
        /// - Output: none; a current request calls one reader with a non-optional limit.
        /// - What: a local chat starts reading immediately even if a server is connected.
        /// - Dependencies: `ChatWindowLogic.initialTail`.
        @MainActor
        package func read(
            isCurrent: @MainActor () -> Bool,
            local: @MainActor (String, Int) -> Void,
            server: @MainActor (String, Int) async -> Void
        ) async {
            guard isCurrent() else { return }
            if useServer {
                await server(sessionID, ChatWindowLogic.initialTail)
            } else {
                local(sessionID, ChatWindowLogic.initialTail)
            }
        }
    }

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
