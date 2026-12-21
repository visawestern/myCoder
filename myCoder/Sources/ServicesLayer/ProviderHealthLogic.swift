import Foundation

import MyCoderCore
import MyCoderStorage
/// Состояние провайдера по последним ответам (книга улучшений, п. 7.3).
package enum ProviderHealthState: Equatable, Sendable {
    case ok
    /// Лимит/квота: следующая проверка через `until`, заявленный сброс — справка.
    case limited(until: Date, claimedReset: Date?)
    /// Ключ не принят (401/403).
    case keyRejected
    /// Временная недоступность (5xx, сеть, пустой ответ).
    case unavailable(reason: String)
}

/// Уровень для цвета точки в UI.
package enum ProviderHealthLevel: String, Sendable {
    case ok
    case warning
    case error
    case unknown
}

/// Решения вокруг здоровья провайдера: классификация ошибки, уровень и
/// короткая подпись. Чистая логика без SwiftUI (книга, п. 7.3).
package enum ProviderHealthLogic {
    /// Через сколько проверяется лимитированный провайдер: заявленному
    /// провайдером сбросу не доверяем (п. 1.2).
    package static let recheckInterval: TimeInterval = 5 * 60

    /// - Input: ошибка хода и «сейчас».
    /// - Output: состояние провайдера.
    /// - What: лимит/квота (включая явную квоту в 403) → limited на 5 минут,
    ///   отказ 401/403 → ключ, 404 →
    ///   недоступен, 5xx/сеть → недоступен, отмена → ok.
    /// - Dependencies: `ModelRotationLogic.classify`, `ChatConsoleLog.shortError`, `diagnosticPreview`.
    package static func classify(error: Error, now: Date = Date()) -> ProviderHealthState {
        if error is CancellationError { return .ok }
        if let chat = error as? DirectChatError {
            switch chat {
            case .http(let status, let body):
                // Keep the dot aligned with rotation for providers that use
                // 403 for quota. A bare "insufficient scope" is a denial.
                if status == 403, case .limit(let claimed) = ModelRotationLogic.classify(chat, now: now) {
                    return .limited(until: now.addingTimeInterval(recheckInterval), claimedReset: claimed)
                }
                if status == 401 || status == 403 { return .keyRejected }
                if status == 404 { return .unavailable(reason: "HTTP 404 (model)") }
                if status == 429 || status == 402 || ModelRotationLogic.mentionsLimit(body) {
                    return .limited(until: now.addingTimeInterval(recheckInterval),
                                    claimedReset: ModelRotationLogic.resetDate(from: body, now: now))
                }
                return .unavailable(reason: "HTTP \(status)")
            case .quotaBlocked(let text):
                return .limited(until: now.addingTimeInterval(recheckInterval),
                                claimedReset: ModelRotationLogic.resetDate(from: text, now: now))
            case .transport(let message):
                return .unavailable(reason: message)
            case .provider(let text):
                if ModelRotationLogic.mentionsLimit(text) {
                    return .limited(until: now.addingTimeInterval(recheckInterval),
                                    claimedReset: ModelRotationLogic.resetDate(from: text, now: now))
                }
                return .unavailable(reason: diagnosticPreview(text, characters: 80))
            case .decode, .emptyResponse:
                return .unavailable(reason: ChatConsoleLog.shortError(chat))
            }
        }
        switch ModelRotationLogic.classify(error, now: now) {
        case .limit(let reset):
            return .limited(until: now.addingTimeInterval(recheckInterval), claimedReset: reset)
        case .transient:
            return .unavailable(reason: ChatConsoleLog.shortError(error))
        case .broken:
            return .unavailable(reason: ChatConsoleLog.shortError(error))
        case .oversizedRequest:
            return .unavailable(reason: "request too big")
        }
    }

    /// - Input: structured error from a successful HTTP response and the current date.
    /// - Output: health for the actual provider, even if answer text was retained.
    /// - What: uses known provider codes as well as the text; never changes retry policy.
    /// - Dependencies: ModelRotationLogic, classify(error:now:).
    static func classify(providerError: ProviderError, now: Date = Date()) -> ProviderHealthState {
        let code = providerError.code?.lowercased() ?? ""
        if code == "403" {
            return classify(error: DirectChatError.http(status: 403, body: providerError.message), now: now)
        }
        if ["401", "invalid_api_key", "authentication_error"].contains(code) {
            return .keyRejected
        }
        if ["402", "429"].contains(code) || ModelRotationLogic.mentionsLimit(code) {
            return .limited(until: now.addingTimeInterval(recheckInterval),
                            claimedReset: ModelRotationLogic.resetDate(from: providerError.message, now: now))
        }
        return classify(error: DirectChatError.provider(providerError.message), now: now)
    }

    /// - Input: состояние (nil — ответов ещё не было).
    /// - Output: уровень для цвета точки.
    /// - What: лимит — жёлтый, отказ/недоступность — красный, нет данных — unknown.
    /// - Dependencies: нет.
    package static func level(for state: ProviderHealthState?) -> ProviderHealthLevel {
        switch state {
        case .none: return .unknown
        case .ok: return .ok
        case .limited: return .warning
        case .keyRejected, .unavailable: return .error
        }
    }

    /// - Input: состояние, «сейчас» и язык окна.
    /// - Output: подпись для подсказки и доступности точки.
    /// - What: лимит показывает обратный отсчёт и заявленный сброс справкой.
    /// - Dependencies: `countdown`, `LocalizationRuntime`, `diagnosticPreview`.
    package static func label(for state: ProviderHealthState?, now: Date = Date(),
                              language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        /// - Input: translation key and optional display values.
        /// - Output: text in the language of the owning view.
        /// - What: resolves the format before substituting display values.
        /// - Dependencies: LocalizationRuntime.
        func label(_ key: String, arguments: String...) -> String {
            let template = LocalizationRuntime.t(key, language: language)
            return arguments.isEmpty ? template : String(format: template, arguments: arguments)
        }
        guard let state else { return label("no recent answer") }
        switch state {
        case .ok:
            return label("working")
        case .limited(let until, let claimed):
            let remaining = until.timeIntervalSince(now)
            var text = remaining.isFinite && remaining > 0
                ? label("limit, check in %@", arguments: countdown(until, now))
                : label("Limit reached; awaiting a fresh provider response")
            if let claimed, claimed.timeIntervalSinceReferenceDate.isFinite {
                // The tooltip stops refreshing at the local deadline. A fixed
                // reported time cannot freeze as a misleading countdown.
                let format = Date.FormatStyle(date: .abbreviated, time: .shortened,
                                              locale: Locale(identifier: language.localeIdentifier))
                text += " · " + label("provider reported reset at %@ (not used)", arguments: claimed.formatted(format))
            }
            return text
        case .keyRejected:
            return label("API key rejected")
        case .unavailable(let reason):
            return label("unavailable: %@", arguments: diagnosticPreview(reason, characters: 200))
        }
    }

    /// - Input: untrusted diagnostic text and its display limit.
    /// - Output: safe preview, or a fixed marker when the diagnostic is oversized.
    /// - What: masks before truncation so a partial secret never reaches the tooltip.
    /// - Dependencies: RawDiagnosticRedaction.
    private static func diagnosticPreview(_ reason: String, characters: Int) -> String {
        let maximumInspectionBytes = 512 * 1024
        guard reason.utf8.prefix(maximumInspectionBytes + 1).count <= maximumInspectionBytes else {
            return "…[masked]"
        }
        return String(RawDiagnosticRedaction.redact(reason).prefix(characters))
    }

    /// - Input: the current provider state and the first presentation date.
    /// - Output: finite tooltip refresh dates, ending at the actual cooldown deadline.
    /// - What: schedules second ticks only for a live limit, without restarting the check
    ///   or making an expired provider look healthy. Bounds the schedule to the recheck window.
    /// - Dependencies: recheckInterval.
    package static func tooltipRefreshDates(for state: ProviderHealthState?, now: Date) -> [Date] {
        guard case .limited(let until, _) = state else { return [] }
        let remaining = until.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else { return [] }
        let span = min(remaining, recheckInterval)
        let start = max(now, until.addingTimeInterval(-span))
        var dates = (0..<Int(span.rounded(.up))).map { start.addingTimeInterval(TimeInterval($0)) }
        if start > now { dates.insert(now, at: 0) }
        dates.append(until)
        return dates
    }

    /// - Input: момент проверки и «сейчас».
    /// - Output: «M:SS» до проверки.
    /// - What: короткий обратный отсчёт для статуса.
    /// - Dependencies: нет.
    package static func countdown(_ until: Date, _ now: Date) -> String {
        let total = Int(max(0, until.timeIntervalSince(now)).rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
