import Foundation

import MyCoderCore
import MyCoderStorage
package actor GitRefreshCoalescer {

    package init() {}
    private var inFlight: [String: Any] = [:]

    /// - Input: `key` — ключ операции; `operation` — асинхронная работа.
    /// - Output: результат операции.
    /// - What: склеивает одинаковые запросы: пока задача в полёте, ждёт её результат.
    /// - Dependencies: `inFlight`.
    package func run<T: Sendable>(key: String, operation: @escaping @Sendable () async -> T) async -> T {
        if let existing = inFlight[key] as? Task<T, Never> {
            return await existing.value
        }

        let task = Task { await operation() }
        inFlight[key] = task
        let value = await task.value
        inFlight[key] = nil
        return value
    }
}
