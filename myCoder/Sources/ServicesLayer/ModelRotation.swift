import Foundation

/// Model rotation (owner 2026-12-13, item 5): when the current model hits a
/// limit, the turn continues on the next model of the rotation list at once;
/// a model that keeps failing is retried a few times, then switched. The
/// first model comes back when its limit resets. Providers usually say when a
/// limit ends; when they do not, the model is checked again every 30 minutes.
/// If every model is limited, the turn waits for the nearest reset instead of
/// stopping, so night work goes on without the owner.

import MyCoderCore
import MyCoderStorage
/// Why one request failed, as far as rotation is concerned.
package enum ModelFailureKind: Equatable {
    /// Rate limit or quota; `resetAt` when the provider said when it ends.
    case limit(resetAt: Date?)
    /// Network, timeout, 5xx, empty answer: worth a few retries.
    case transient
    /// The model itself refuses (unknown model, bad request): switch at once.
    case broken
}

/// One model the turn can run on.
package struct RotationTarget: Equatable, Sendable {
    package let providerID: String
    package let baseURL: String
    package let apiKey: String?
    package let model: String

    package init(providerID: String, baseURL: String, apiKey: String?, model: String) {
        self.providerID = providerID
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    /// Cooldown key: the same model at the same provider.
    package var key: String { "\(providerID)::\(model)" }
}

/// Pure decisions of the rotation.
package enum ModelRotationLogic {
    /// Recheck interval when the provider did not say when the limit ends.
    package static let defaultRecheck: TimeInterval = 30 * 60
    /// Retries of a transient failure before switching to the next model.
    package static let transientRetries = 3
    /// Longest single wait when every model is limited.
    package static let maxWait: TimeInterval = 8 * 60 * 60
    /// Marker the streamer appends to an HTTP error body from the headers.
    package static let retryAfterMarker = "[retry-after:"

    /// - Input: ошибка запроса, текущее время.
    /// - Output: лимит (с временем сброса, если известно), временный сбой или поломка.
    /// - What: 429/402 и тексты про квоту/кредиты — лимит; 408/5xx/сеть/пустой
    ///   ответ — временный сбой; прочие 4xx — модель не работает.
    /// - Dependencies: `DirectChatError`, `resetDate`.
    package static func classify(_ error: Error, now: Date = Date()) -> ModelFailureKind {
        if let chat = error as? DirectChatError {
            switch chat {
            case .quotaBlocked(let text):
                return .limit(resetAt: resetDate(from: text, now: now))
            case .http(let status, let body):
                if status == 429 || status == 402 || mentionsLimit(body) {
                    return .limit(resetAt: resetDate(from: body, now: now))
                }
                if status == 408 || status >= 500 { return .transient }
                return .broken
            case .transport, .emptyResponse, .decode:
                return .transient
            }
        }
        if error is URLError { return .transient }
        return mentionsLimit(error.localizedDescription)
            ? .limit(resetAt: resetDate(from: error.localizedDescription, now: now))
            : .transient
    }

    /// - Input: текст ошибки. - Output: true — текст говорит о лимите или квоте.
    /// - What: распознаёт типичные фразы провайдеров. - Dependencies: нет.
    package static func mentionsLimit(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["rate limit", "rate_limit", "ratelimit", "quota", "insufficient", "credits",
                "too many requests", "limit exceeded", "usage limit", "resource_exhausted"]
            .contains { lower.contains($0) }
    }

    /// When the provider says the limit ends, from the error text.
    ///
    /// - Input: текст ошибки (с меткой заголовков от стримера), текущее время.
    /// - Output: время сброса или nil, если провайдер его не сообщил.
    /// - What: понимает `[retry-after: N]` (секунды или дата из заголовков),
    ///   OpenRouter `X-RateLimit-Reset` (мс эпохи), Google `retryDelay: "Ns"`,
    ///   фразы «try again in N seconds/minutes/hours».
    /// - Dependencies: `parseRetryAfterValue`.
    package static func resetDate(from text: String, now: Date = Date()) -> Date? {
        if let range = text.range(of: retryAfterMarker) {
            let tail = text[range.upperBound...]
            let value = tail.prefix { $0 != "]" }.trimmingCharacters(in: .whitespaces)
            if let date = parseRetryAfterValue(value, now: now) { return date }
        }
        if let millis = firstNumber(after: "X-RateLimit-Reset", in: text), millis > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: millis / 1000)
        }
        if let seconds = firstNumber(after: "retryDelay", in: text) {
            return now.addingTimeInterval(seconds)
        }
        let lower = text.lowercased()
        for phrase in ["try again in", "retry after", "reset in", "resets in"] {
            guard let range = lower.range(of: phrase) else { continue }
            let tail = String(lower[range.upperBound...].prefix(40))
            if let interval = interval(fromPhrase: tail) { return now.addingTimeInterval(interval) }
        }
        return nil
    }

    /// - Input: значение Retry-After/x-ratelimit-reset, время.
    /// - Output: дата сброса.
    /// - What: число секунд, мс эпохи, секунды эпохи или HTTP-дата.
    /// - Dependencies: `DateFormatter`.
    package static func parseRetryAfterValue(_ value: String, now: Date) -> Date? {
        if let number = Double(value) {
            if number > 1_000_000_000_000 { return Date(timeIntervalSince1970: number / 1000) }
            if number > 1_000_000_000 { return Date(timeIntervalSince1970: number) }
            return now.addingTimeInterval(number)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }

    /// - Input: заголовки HTTP-ответа. - Output: значение сброса или nil.
    /// - What: Retry-After, затем x-ratelimit-reset(-requests/-tokens).
    /// - Dependencies: нет.
    package static func retryAfterHeader(_ headers: [String: String]) -> String? {
        let lowered = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        for name in ["retry-after", "x-ratelimit-reset", "x-ratelimit-reset-requests", "x-ratelimit-reset-tokens"] {
            if let value = lowered[name]?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
                return durationSeconds(value).map { String(Int($0)) } ?? value
            }
        }
        return nil
    }

    /// - Input: строка вида «20s», «1m30s», «2h». - Output: секунды или nil.
    /// - What: формат OpenAI x-ratelimit-reset-*. - Dependencies: нет.
    package static func durationSeconds(_ text: String) -> TimeInterval? {
        guard text.contains(where: { "smh".contains($0) }), Double(text) == nil else { return nil }
        var total: TimeInterval = 0
        var number = ""
        for character in text {
            if character.isNumber || character == "." { number.append(character); continue }
            guard let value = Double(number) else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
            number = ""
        }
        return number.isEmpty ? total : nil
    }

    /// - Input: ключ и текст. - Output: первое число после ключа или nil.
    /// - What: ищет «ключ ... 123» в JSON/тексте ошибки. - Dependencies: нет.
    package static func firstNumber(after key: String, in text: String) -> Double? {
        guard let range = text.range(of: key, options: .caseInsensitive) else { return nil }
        let tail = text[range.upperBound...].prefix(40)
        let digits = tail.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }
        return Double(digits)
    }

    /// - Input: хвост фразы «try again in …». - Output: интервал или nil.
    /// - What: «20 seconds», «5 minutes», «1 hour», «12.5s». - Dependencies: нет.
    package static func interval(fromPhrase tail: String) -> TimeInterval? {
        let trimmed = tail.drop { !$0.isNumber }
        let digits = trimmed.prefix { $0.isNumber || $0 == "." }
        guard let value = Double(digits) else { return nil }
        let unit = trimmed.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        if unit.hasPrefix("h") { return value * 3600 }
        if unit.hasPrefix("m") && !unit.hasPrefix("ms") { return value * 60 }
        if unit.hasPrefix("ms") { return value / 1000 }
        return value
    }

    /// - Input: ошибка лимита, время. - Output: до какого времени модель отдыхает.
    /// - What: время сброса провайдера или проверка через 30 минут.
    /// - Dependencies: `defaultRecheck`.
    package static func cooldownUntil(resetAt: Date?, now: Date) -> Date {
        guard let resetAt else { return now.addingTimeInterval(defaultRecheck) }
        return max(resetAt, now)
    }
}
