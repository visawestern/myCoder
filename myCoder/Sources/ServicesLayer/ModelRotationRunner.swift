import Foundation

import MyCoderCore
import MyCoderStorage
/// Cooldowns of limited models. Shared between turns: the next turn starts on
/// a free model, and the first model comes back once its cooldown has passed.
package final class ModelCooldownStore: @unchecked Sendable {

    package init() {}
    package static let shared = ModelCooldownStore()
    private let lock = NSLock()
    private var until: [String: Date] = [:]

    /// - Input: ключ модели, время. - Output: до какого времени модель отдыхает, nil — свободна.
    /// - What: прошедший срок снимается сам. - Dependencies: `NSLock`.
    package func cooldown(for key: String, now: Date) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let date = until[key] else { return nil }
        if date <= now { until[key] = nil; return nil }
        return date
    }

    /// - Input: ключ модели, время конца отдыха. - Output: нет.
    /// - What: запоминает лимит модели. - Dependencies: `NSLock`.
    package func setCooldown(_ key: String, until date: Date) {
        lock.lock(); defer { lock.unlock() }
        until[key] = date
    }

    /// - Input: нет. - Output: нет.
    /// - What: сброс всех лимитов (тесты). - Dependencies: `NSLock`.
    package func reset() {
        lock.lock(); defer { lock.unlock() }
        until.removeAll()
    }
}

/// What the orchestrator says about a failing model.
package enum RotationAdvice: Equatable {
    case retry
    case switchModel
}

/// Why the turn moved to another model.
package enum RotationSwitchReason: Equatable {
    case limit
    case failing
    case broken
}

/// What the rotation tells the chat.
package enum RotationEvent: Equatable {
    case switched(from: RotationTarget, to: RotationTarget, reason: RotationSwitchReason)
    case waiting(until: Date)
}

/// Runs one request with rotation over an ordered list of models.
package struct ModelRotationRunner {
    package let targets: [RotationTarget]
    package var store: ModelCooldownStore = .shared
    package var now: @Sendable () -> Date = { Date() }
    package var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
    /// Orchestrator mode: reads the error and says retry or switch.
    package var advisor: ((RotationTarget, String) async -> RotationAdvice?)?
    /// Total requests in one call, over all models.
    package var maxAttempts = 40
    /// Waits for a reset in one call when every model is limited.
    package var maxWaits = 12
    /// Rest of a model that kept failing (not a limit).
    package var failingRest: TimeInterval = 5 * 60

    package init(targets: [RotationTarget], store: ModelCooldownStore = .shared, now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }, advisor: ((RotationTarget, String) async -> RotationAdvice?)? = nil, maxAttempts: Int = 40, maxWaits: Int = 12, failingRest: TimeInterval = 5 * 60) {
        self.targets = targets
        self.store = store
        self.now = now
        self.sleep = sleep
        self.advisor = advisor
        self.maxAttempts = maxAttempts
        self.maxWaits = maxWaits
        self.failingRest = failingRest
    }

    /// - Input: первая модель и список ротации. - Output: список без повторов.
    /// - What: первая модель всегда первой. - Dependencies: `RotationTarget.key`.
    package static func targets(primary: RotationTarget, rotation: [RotationTarget]) -> [RotationTarget] {
        var seen: Set<String> = []
        return ([primary] + rotation).filter { seen.insert($0.key).inserted }
    }

    /// Sends with rotation: a limit switches to the next model at once, a
    /// transient failure is retried a few times first, a broken model is
    /// skipped for this request; when all are limited, waits for the nearest
    /// reset (cancellable).
    ///
    /// - Input: колбэк событий, сама операция над моделью.
    /// - Output: результат и модель, на которой он получен.
    /// - What: каждый раз берёт первую свободную модель списка — так первая
    ///   возвращается, когда её лимит сбросился.
    /// - Dependencies: `ModelRotationLogic`, `ModelCooldownStore`, `RequestRetryPolicy`.
    package func run<T>(onEvent: (RotationEvent) -> Void,
                operation: (RotationTarget) async throws -> T) async throws -> (value: T, target: RotationTarget) {
        var skipped: Set<String> = []
        var failures: [String: Int] = [:]
        var attempts = 0
        var waits = 0
        var current: RotationTarget?
        var reason = RotationSwitchReason.limit
        var lastError: Error?
        while attempts < maxAttempts {
            try Task.checkCancellation()
            let time = now()
            let usable = targets.filter { !skipped.contains($0.key) }
            guard !usable.isEmpty else { break }
            guard let target = usable.first(where: { store.cooldown(for: $0.key, now: time) == nil }) else {
                guard waits < maxWaits,
                      let earliest = usable.compactMap({ store.cooldown(for: $0.key, now: time) }).min() else { break }
                waits += 1
                let wait = min(max(earliest.timeIntervalSince(time), 1), ModelRotationLogic.maxWait)
                onEvent(.waiting(until: time.addingTimeInterval(wait)))
                try await sleep(wait)
                continue
            }
            if let previous = current, previous != target {
                onEvent(.switched(from: previous, to: target, reason: reason))
            }
            current = target
            attempts += 1
            do {
                return (try await operation(target), target)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                lastError = error
                reason = await handle(error, target: target, failures: &failures, skipped: &skipped)
            }
        }
        throw lastError ?? DirectChatError.transport("model rotation: no model left")
    }

    /// - Input: ошибка, модель, счётчики. - Output: причина, если будет смена модели.
    /// - What: лимит — отдых до сброса; временный сбой — повтор с паузой, после
    ///   нескольких — отдых 5 минут; поломка — модель пропускается. Оркестратор
    ///   (если есть) может сказать «повторить» или «переключить».
    /// - Dependencies: `ModelRotationLogic.classify/cooldownUntil`, `advisor`.
    private func handle(_ error: Error,
                        target: RotationTarget,
                        failures: inout [String: Int],
                        skipped: inout Set<String>) async -> RotationSwitchReason {
        let time = now()
        switch ModelRotationLogic.classify(error, now: time) {
        case .limit(let resetAt):
            store.setCooldown(target.key, until: ModelRotationLogic.cooldownUntil(resetAt: resetAt, now: time))
            return .limit
        case .transient, .broken:
            let kind = ModelRotationLogic.classify(error, now: time)
            let count = (failures[target.key] ?? 0) + 1
            failures[target.key] = count
            let advice = await advisor?(target, error.localizedDescription)
            let deterministicRetry = kind == .transient && count < ModelRotationLogic.transientRetries
            let retry = count < ModelRotationLogic.transientRetries * 2 && (advice.map { $0 == .retry } ?? deterministicRetry)
            if retry {
                try? await sleep(RequestRetryPolicy.delayBeforeRetry(attempt: count))
                return .failing
            }
            if kind == .broken {
                skipped.insert(target.key)
                return .broken
            }
            store.setCooldown(target.key, until: time.addingTimeInterval(failingRest))
            return .failing
        }
    }
}
