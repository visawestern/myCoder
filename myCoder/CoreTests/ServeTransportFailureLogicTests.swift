import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `ServeTransportFailureLogic`: isConnectionFailure — URLError
/// (любой), текстовые маркеры (connection failed / network connection /
/// timed out / not connected) в любом регистре, посторонняя ошибка → false;
/// shouldMarkServerDisconnected — матрица (serve-маршрут × отказ связи):
/// только serve-маршрут с отказом связи гасит индикатор; MIMO_Serve в
/// описании — фиксированная строка.
@Suite("ServeTransportFailureLogic — отказ транспорта Serve")
struct ServeTransportFailureLogicTests {

    private struct PlainError: LocalizedError {
        var errorDescription: String?
    }

    @Test("isConnectionFailure: URLError любого вида → true")
    func urlErrors() {
        #expect(ServeTransportFailureLogic.isConnectionFailure(URLError(.notConnectedToInternet)))
        #expect(ServeTransportFailureLogic.isConnectionFailure(URLError(.timedOut)))
        #expect(ServeTransportFailureLogic.isConnectionFailure(URLError(.badServerResponse)))
    }

    @Test("isConnectionFailure: текстовые маркеры (в любом регистре)")
    func textualMarkers() {
        let markers = [
            "Connection failed",
            "NETWORK CONNECTION lost",
            "The request timed out",
            "Serve is not connected"
        ]
        for marker in markers {
            #expect(ServeTransportFailureLogic.isConnectionFailure(PlainError(errorDescription: marker)),
                    "маркер: \(marker)")
        }
    }

    @Test("isConnectionFailure: посторонняя ошибка → false")
    func unrelated() {
        #expect(!ServeTransportFailureLogic.isConnectionFailure(PlainError(errorDescription: "Invalid token")))
        #expect(!ServeTransportFailureLogic.isConnectionFailure(PlainError(errorDescription: nil)))
        #expect(!ServeTransportFailureLogic.isConnectionFailure(PlainError(errorDescription: "model canceled the turn")))
    }

    @Test("shouldMarkServerDisconnected: матрица маршрут × отказ")
    func matrix() {
        let connection = URLError(.notConnectedToInternet)
        let unrelated = PlainError(errorDescription: "bad token")
        #expect(ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: true, error: connection))
        #expect(!ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: false, error: connection),
                "не-serve маршрут не гасит Serve")
        #expect(!ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: true, error: unrelated),
                "посторонняя ошибка на serve-маршруте тоже не гасит")
    }

    @Test("disconnectedMessage: фиксированная инструкция пользователю")
    func message() {
        #expect(ServeTransportFailureLogic.disconnectedMessage.contains("Serve"))
        #expect(ServeTransportFailureLogic.disconnectedMessage.contains("Reconnect"))
    }
}