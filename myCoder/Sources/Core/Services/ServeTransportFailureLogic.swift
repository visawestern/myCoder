import Foundation

/// Pure classification for the boundary between a failed MiMo Serve transport
/// and unrelated direct/web provider errors. The UI uses this only for the
/// `.mimoServe` route so a local, custom, or browser failure never marks Serve
/// disconnected.
package enum ServeTransportFailureLogic {
    package static let disconnectedMessage =
        "myCoder Serve connection was lost. Reconnect myCoder Serve and retry."

    /// Ошибка — отмена хода, а не сбой сети.
    ///
    /// - Input: ошибка транспорта.
    /// - Output: `true` для `CancellationError` и `URLError.cancelled`.
    /// - What: P4 (ревью 2026-12-13) — Stop не должен помечать Serve
    ///   отключённым.
    /// - Dependencies: нет.
    package static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    /// - Input: `error` — ошибка транспорта.
    /// - Output: true, если это сетевое/соединительное падение, не отмена.
    /// - What: отсекает отмену, распознаёт URLError и типовые тексты.
    /// - Dependencies: `isCancellation`.
    package static func isConnectionFailure(_ error: Error) -> Bool {
        if isCancellation(error) { return false }
        if error is URLError { return true }
        let description = error.localizedDescription.lowercased()
        return description == "connection failed"
            || description.contains("network connection")
            || description.contains("timed out")
            || description.contains("not connected")
    }

    /// - Input: `isServeRoute`; `error`.
    /// - Output: true, если serve-маршрут упал по соединению.
    /// - What: комбинирует маршрут и классификацию ошибки.
    /// - Dependencies: `isConnectionFailure`.
    package static func shouldMarkServerDisconnected(isServeRoute: Bool, error: Error) -> Bool {
        isServeRoute && isConnectionFailure(error)
    }
}
