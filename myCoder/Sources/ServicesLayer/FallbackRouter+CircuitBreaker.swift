import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage

/// Предохранитель повторных попыток (circuit breaker) и его сохранение между
/// запусками; основной маршрутизатор зовёт `isCircuitOpen`/`recordAttempt`.
extension FallbackRouter {
    /// UserDefaults key for circuit breaker state
    private static let circuitBreakerKey = "SmartSendCircuitBreaker"

    /// Состояние circuit breaker: счётчики подряд идущих сбоев, время
    /// последнего сбоя и флаг сохранения в UserDefaults. Всё под одним
    /// `Mutex` (F-LLM-1, книга п. 4.2): конкурентные отправки из разных
    /// чатов раньше гонялись на словарях; `nonisolated(unsafe)` и `NSLock` убраны.
    private struct Circuit {
        /// Whether to persist state (disabled during tests).
        var persist = true
        /// Track consecutive failures per method.
        var failureCounts: [String: Int] = [:]
        /// Time of the last failure per method.
        var lastFailureTimes: [String: Date] = [:]

        /// Load circuit breaker state from UserDefaults (merge, don't replace).
        /// - Input: none.
        /// - Output: none (сливает сохранённое состояние в словари).
        /// - What: загрузка персистентного состояния circuit breaker.
        /// - Dependencies: `persist`, UserDefaults.
        mutating func loadPersisted() {
            guard persist else { return }
            guard let data = UserDefaults.standard.data(forKey: FallbackRouter.circuitBreakerKey),
                  let state = try? JSONDecoder().decode([String: CircuitBreakerState].self, from: data) else {
                return
            }
            for (method, state) in state where failureCounts[method] == nil {
                // Only update if not already set in memory
                failureCounts[method] = state.failureCount
                lastFailureTimes[method] = state.lastFailureTime
            }
        }

        /// Save circuit breaker state to UserDefaults.
        /// - Input: none.
        /// - Output: none (пишет словари в UserDefaults).
        /// - What: сохранение персистентного состояния circuit breaker.
        /// - Dependencies: `persist`, UserDefaults.
        func savePersisted() {
            guard persist else { return }
            var state: [String: CircuitBreakerState] = [:]
            for (method, count) in failureCounts {
                state[method] = CircuitBreakerState(
                    failureCount: count,
                    lastFailureTime: lastFailureTimes[method]
                )
            }
            if let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: FallbackRouter.circuitBreakerKey)
            }
        }

        /// - Input: имя метода; сбрасывать ли истёкший счётчик.
        /// - Output: true, если цепь разомкнута (метод пропускается).
        /// - What: порог и кулдаун; по истечении кулдауна счётчик обнуляется.
        /// - Dependencies: `circuitBreakerThreshold`, `circuitBreakerCooldown`.
        mutating func isOpen(method: String) -> (open: Bool, reset: Bool) {
            guard let count = failureCounts[method],
                  let lastFailure = lastFailureTimes[method],
                  count >= FallbackRouter.circuitBreakerThreshold else {
                return (false, false)
            }
            if Date().timeIntervalSince(lastFailure) < FallbackRouter.circuitBreakerCooldown {
                return (true, false)
            }
            // Cooldown expired, reset
            failureCounts[method] = 0
            return (false, true)
        }

        /// - Input: имя метода и исход попытки.
        /// - Output: нет.
        /// - What: успех обнуляет счётчик, сбой увеличивает и ставит время.
        /// - Dependencies: нет.
        mutating func record(method: String, success: Bool) {
            if success {
                failureCounts[method] = 0
            } else {
                failureCounts[method] = (failureCounts[method] ?? 0) + 1
                lastFailureTimes[method] = Date()
            }
        }
    }

    private static let circuit = Mutex(Circuit())
    // MARK: - Persistence

    /// Circuit breaker state for persistence
    private struct CircuitBreakerState: Codable {
        package let failureCount: Int
        package let lastFailureTime: Date?
    }

    // MARK: - Circuit Breaker

    /// Check if circuit is open (method should be skipped).
    /// - Input: имя метода.
    /// - Output: true — метод пропускается.
    /// - What: подмешивает сохранённое состояние, проверяет порог; сброс по
    ///   кулдауну сохраняется. Всё — одна секция.
    /// - Dependencies: `circuit`.
    static func isCircuitOpen(method: String) -> Bool {
        circuit.withLock { circuit in
            circuit.loadPersisted()
            let verdict = circuit.isOpen(method: method)
            if verdict.reset { circuit.savePersisted() }
            return verdict.open
        }
    }

    /// Record attempt result for circuit breaker.
    /// - Input: имя метода и исход.
    /// - Output: нет.
    /// - What: подмешать сохранённое, записать исход, сохранить — одна секция.
    /// - Dependencies: `circuit`.
    static func recordAttempt(method: String, success: Bool) {
        circuit.withLock { circuit in
            circuit.loadPersisted()
            circuit.record(method: method, success: success)
            circuit.savePersisted()
        }
    }

    // MARK: - Testing Helpers

    /// Reset circuit breaker state for a method (testing only)
    /// - Input: `method` — String
    /// - Output: нет
    /// - What: Reset circuit breaker state for a method (testing only)
    /// - Dependencies: `UserDefaults.standard`
    package static func resetCircuitBreaker(method: String) {
        circuit.withLock { circuit in
            UserDefaults.standard.removeObject(forKey: circuitBreakerKey)
            circuit.failureCounts[method] = nil
            circuit.lastFailureTimes[method] = nil
        }
    }

    /// Disable persistence for tests
    /// - Input: нет
    /// - Output: нет
    /// - What: Disable persistence for tests
    /// - Dependencies: нет
    package static func disablePersistenceForTesting() {
        circuit.withLock { $0.persist = false }
    }

    /// Re-enable persistence after tests
    /// - Input: нет
    /// - Output: нет
    /// - What: Re-enable persistence after tests
    /// - Dependencies: нет
    package static func enablePersistenceForTesting() {
        circuit.withLock { $0.persist = true }
    }

    /// Check if circuit is open (testing only) - reads from in-memory state only
    /// - Input: `method` — String
    /// - Output: Bool
    /// - What: Check if circuit is open (testing only) - reads from in-memory state only
    /// - Dependencies: нет
    package static func isCircuitOpenForTesting(method: String) -> Bool {
        circuit.withLock { $0.isOpen(method: method).open }
    }

    /// Record attempt for testing - writes to in-memory state only
    /// - Input: `method` — String, `success` — Bool
    /// - Output: нет
    /// - What: Record attempt for testing - writes to in-memory state only
    /// - Dependencies: нет
    package static func recordAttemptForTesting(method: String, success: Bool) {
        circuit.withLock { $0.record(method: method, success: success) }
    }

    /// Set last failure time for testing - writes to in-memory state only
    /// - Input: `method` — String, `time` — Date
    /// - Output: нет
    /// - What: Set last failure time for testing - writes to in-memory state only
    /// - Dependencies: нет
    package static func setLastFailureTimeForTesting(method: String, time: Date) {
        circuit.withLock { $0.lastFailureTimes[method] = time }
    }

    /// Current consecutive-failure count (testing only, F-LLM-1).
    /// - Input: `method` — String
    /// - Output: Int
    /// - What: Current consecutive-failure count (testing only, F-LLM-1).
    /// - Dependencies: нет
    package static func failureCountForTesting(method: String) -> Int {
        circuit.withLock { $0.failureCounts[method] ?? 0 }
    }
}
