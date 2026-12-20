import Foundation
import Synchronization
import Darwin

/// Tracks live language-server PIDs so app termination can stop them
/// synchronously. `Process` does not kill children when the app exits, and an
/// orphaned SourceKit-LSP would keep indexing in the background.
/// Набор pid под `Mutex` (книга, п. 4.2): класс `Sendable` без `@unchecked`.
package final class LSPProcessRegistry: Sendable {
    /// Общий экземпляр процесса (книга, п. 3.4): pid языковых серверов
    /// убиваются при выходе, в том числе из обработчиков сигналов, где
    /// окружения окна уже нет.
    package static let shared = LSPProcessRegistry()
    private let pids = Mutex<Set<pid_t>>([])

    /// - Input: pid запущенного сервера.
    /// - Output: нет.
    /// - What: добавляет pid в набор под замком.
    /// - Dependencies: `Mutex`.
    package func register(_ pid: pid_t) {
        pids.withLock { _ = $0.insert(pid) }
    }

    /// - Input: pid завершённого сервера.
    /// - Output: нет.
    /// - What: убирает pid из набора под замком.
    /// - Dependencies: `Mutex`.
    package func unregister(_ pid: pid_t) {
        pids.withLock { _ = $0.remove(pid) }
    }

    /// Send SIGTERM to every tracked server and forget them. Called from the
    /// app delegate's synchronous shutdown path.
    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимок и очистка набора — одна операция `withLock`; сигналы шлются вне замка.
    /// - Dependencies: `Mutex`, `kill`.
    package func terminateAll() {
        let snapshot = pids.withLock { pids in
            let current = pids
            pids.removeAll()
            return current
        }
        for pid in snapshot {
            kill(pid, SIGTERM)
        }
    }
}
