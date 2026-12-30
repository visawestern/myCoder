import Foundation

/// Model rotation (owner 2026-12-13, item 5; directive 2026-12-16, book
/// items 1.2 and 1.8): when the current model hits a limit, the turn continues
/// on the next model of the rotation list at once; a model that keeps failing
/// is retried a few times, then switched. A limited or refusing model is
/// checked again every 5 minutes, whatever reset time the provider claims
/// (opencode says «40 000 s» and resets in 5–7 hours, or earlier). If every
/// model is unavailable, the turn waits for the nearest 5-minute check and
/// goes on; only «Stop» or quitting the app ends it.

import MyCoderCore
import MyCoderStorage
/// Why one request failed, as far as rotation is concerned.
package enum ModelFailureKind: Equatable {
    /// Rate limit or quota; `resetAt` when the provider said when it ends.
    case limit(resetAt: Date?)
    /// Network, timeout, 5xx, empty answer: worth a few retries.
    case transient
    /// The model itself refuses (unknown model, bad key, bad request): switch
    /// at once and check it again in 5 minutes (a key can be topped up, a
    /// model can come back).
    case broken
    /// The request itself is too big for the provider (max_tokens or context):
    /// the same body will never pass, so the request is fixed and resent.
    case oversizedRequest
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
    /// How often a limited or refusing model is checked again (directive
    /// 2026-12-16): the provider's own reset time is not trusted.
    package static let recheckInterval: TimeInterval = 5 * 60
    /// Retries of a transient failure before switching to the next model.
    package static let transientRetries = 3
    /// Smallest output limit a too-big request is cut down to.
    package static let minMaxTokens = 256
    /// Marker the streamer appends to an HTTP error body from the headers.
    package static let retryAfterMarker = "[retry-after:"

    /// - Input: ошибка запроса, текущее время.
    /// - Output: лимит (с временем сброса, если известно), временный сбой или поломка.
    /// - What: 429/402 и тексты про квоту/кредиты — лимит; слишком большой
    ///   запрос (max_tokens, контекст) — запрос надо исправить; 408/5xx/сеть/
    ///   пустой ответ/ошибка внутри SSE или тела 2xx — временный сбой (лимит и
    ///   большой запрос в тексте ошибки распознаются); прочие 4xx — модель
    ///   не работает (проверка через 5 минут).
    /// - Dependencies: `DirectChatError`, `resetDate`, `isOversizedRequest`.
    package static func classify(_ error: Error, now: Date = Date()) -> ModelFailureKind {
        if let chat = error as? DirectChatError {
            switch chat {
            case .quotaBlocked(let text):
                return .limit(resetAt: resetDate(from: text, now: now))
            case .http(let status, let body):
                if status >= 400, ![401, 402, 403, 404, 429].contains(status), isOversizedRequest(body) { return .oversizedRequest }
                // 403 can mean insufficient permissions as well as credits.
                if status == 429 || status == 402 || mentionsLimit(body, acceptsBareInsufficient: status != 403) {
                    return .limit(resetAt: resetDate(from: body, now: now))
                }
                if [401, 403, 404].contains(status) { return .broken }
                if status == 408 || status >= 500 || retryHint(body) == true { return .transient }
                return .broken
            case .provider(let text):
                if isOversizedRequest(text) { return .oversizedRequest }
                if mentionsLimit(text) { return .limit(resetAt: resetDate(from: text, now: now)) }
                return .transient
            case .transport, .emptyResponse, .decode:
                return .transient
            }
        }
        if error is URLError { return .transient }
        return mentionsLimit(error.localizedDescription)
            ? .limit(resetAt: resetDate(from: error.localizedDescription, now: now))
            : .transient
    }

    /// - Input: тело ошибки с необязательной припиской Retry-After.
    /// - Output: явный совет провайдера о повторе.
    /// - What: читает только поле JSON, не принимает слово в сообщении за флаг.
    /// - Dependencies: `JSONValue.parsedIfJSON`.
    private static func retryHint(_ body: String) -> Bool? {
        guard body.contains("retryable") else { return nil }
        let payload = body.components(separatedBy: retryAfterMarker)[0]
        let root = JSONValue.parsedIfJSON(Data(payload.utf8))
        return root?["error"]?["retryable"]?.boolValue ?? root?["retryable"]?.boolValue
    }

    /// - Input: ошибка API.
    /// - Output: нужен ли совет оркестратора.
    /// - What: не позволяет совету переопределить известную ошибку или указание провайдера.
    /// - Dependencies: classify, retryHint.
    package static func needsAdvice(_ error: Error) -> Bool {
        if error is URLError { return false }
        guard let chat = error as? DirectChatError else {
            return !mentionsLimit(error.localizedDescription)
        }
        guard case .http(let status, let body) = chat else { return false }
        return classify(chat) == .broken && ![401, 403, 404].contains(status) && retryHint(body) == nil
    }

    /// - Input: текст ошибки и разрешение считать голое insufficient признаком лимита.
    /// - Output: true, если текст указывает на лимит или квоту.
    /// - What: 403 требует контекста квоты; insufficient scope не доказывает лимит.
    /// - Dependencies: нет.
    package static func mentionsLimit(_ text: String, acceptsBareInsufficient: Bool = true) -> Bool {
        let lower = text.lowercased()
        if acceptsBareInsufficient && lower.contains("insufficient") { return true }
        return ["rate limit", "rate_limit", "ratelimit", "quota", "credits",
                "insufficient credit", "insufficient balance", "insufficient funds",
                "insufficient_credit", "insufficient_balance", "insufficient_funds",
                "too many requests", "limit exceeded", "usage limit", "resource_exhausted",
                "free_tier", "free tier"]
            .contains { lower.contains($0) }
    }

    /// - Input: текст ошибки. - Output: true — провайдер отверг слишком большой запрос.
    /// - What: kitani «No eligible deployment» на большом max_tokens, OpenAI
    ///   `context_length_exceeded`, «maximum context length», жалобы на
    ///   max_tokens — такой запрос надо уменьшить, а не слать то же тело.
    /// - Dependencies: нет.
    package static func isOversizedRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["no eligible deployment", "max_tokens", "max_completion_tokens", "max_output_tokens",
                "context_length_exceeded", "maximum context length", "context window", "context limit exceeded"]
            .contains { lower.contains($0) }
    }

    /// - Input: параметры запроса. - Output: те же параметры с вдвое меньшим
    ///   `maxTokens` или nil, если уменьшать нечего.
    /// - What: max_tokens не задан или уже на минимуме — исправить запрос
    ///   этим способом нельзя. - Dependencies: `minMaxTokens`.
    package static func reducedMaxTokens(_ parameters: ModelCallParameters) -> ModelCallParameters? {
        guard let current = parameters.maxTokens, current > minMaxTokens else { return nil }
        var reduced = parameters
        reduced.maxTokens = max(minMaxTokens, current / 2)
        return reduced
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
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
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

    /// - Input: заявленное провайдером время сброса (только справка), время.
    /// - Output: когда модель проверить снова.
    /// - What: всегда через 5 минут (директива 2026-12-16): заявленному
    ///   времени не верим — opencode пишет «40 000 с», а сброс через 5–7 ч.
    /// - Dependencies: `recheckInterval`.
    package static func cooldownUntil(resetAt _: Date?, now: Date) -> Date {
        now.addingTimeInterval(recheckInterval)
    }

    /// - Input: секунды. - Output: «11 ч 6 мин» на языке системы.
    /// - What: длительность для статуса и консоли, не больше двух единиц.
    /// - Dependencies: `DateComponentsFormatter`.
    package static func humanDuration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(0, seconds.rounded())) ?? "\(Int(seconds)) s"
    }
}

/// Fixes of a too-big request for one turn (book item 1.2): when a provider
/// rejects the size, the next request of that model goes with half the
/// `max_tokens`, not with the same body again. Used inside one turn only.
package final class RequestParameterFixes {
    private var reduced: [String: ModelCallParameters] = [:]
    private let defaults: UserDefaults
    private let providers: [CustomProvider]?

    package init(defaults: UserDefaults = .standard, providers: [CustomProvider]? = nil) {
        self.defaults = defaults
        self.providers = providers
    }

    /// - Input: модель. - Output: параметры запроса с учётом исправлений.
    /// - What: уменьшенные в этом ходе параметры или сохранённые в меню модели.
    /// - Dependencies: `ModelCallParametersStore`.
    package func parameters(for model: String) -> ModelCallParameters {
        reduced[model] ?? ModelParameterResolver.parameters(for: model, defaults: defaults, providers: providers)
    }

    /// - Input: модель. - Output: true — следующий запрос будет меньше.
    /// - What: вдвое уменьшает max_tokens; false — уменьшать нечего (запрос
    ///   исправить этим способом нельзя). - Dependencies: `ModelRotationLogic.reducedMaxTokens`.
    @discardableResult
    package func reduce(model: String) -> Bool {
        guard let next = ModelRotationLogic.reducedMaxTokens(parameters(for: model)) else { return false }
        reduced[model] = next
        return true
    }
}
