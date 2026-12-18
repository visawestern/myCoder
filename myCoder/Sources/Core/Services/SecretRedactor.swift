import Foundation
import Synchronization

/// Маскирование секретов в диагностических выводах (книга, п. 8.1).
///
/// Ключи хранятся в UserDefaults по решению владельца, но консоль, логи,
/// экспорт чата, «Сырой ответ» и вывод инструментов агента не должны нести
/// сами значения: известные ключи (зарегистрированные из настроек и пула)
/// заменяются на `sk-…[masked]`, а строки с префиксами известных провайдеров
/// маскируются даже без регистрации.
package enum SecretRedactor {
    /// Зарегистрированные ключи под `Mutex` (книга, п. 4.2).
    private static let known = Mutex<[String: String]>([:])
    /// Минимальная длина значения, которое считается ключом.
    package static let minimumSecretLength = 8

    /// - Input: значение, похожее на ключ (может быть nil/коротким).
    /// - Output: нет.
    /// - What: запоминает ключ, чтобы он маскировался во всех выводах.
    /// - Dependencies: `Mutex`.
    package static func register(_ secret: String?) {
        guard let secret, isSecretLike(secret) else { return }
        if known.withLock({ $0[secret] != nil }) { return }
        let variants = representations(of: secret)
        known.withLock { $0.merge(variants) { current, _ in current } }
    }

    /// - Input: значение из хранилища ключей.
    /// - Output: исходная и экранированные формы с безопасной заменой.
    /// - What: обрабатывает JSON логов и вложенные аргументы инструментов
    ///   с обоими режимами экранирования косой черты.
    /// - Dependencies: JSONSerialization, mask.
    private static func representations(of secret: String) -> [String: String] {
        let replacement = mask(secret)
        var forms = [secret: replacement]
        for options: JSONSerialization.WritingOptions in [[], .withoutEscapingSlashes] {
            do {
                let data = try JSONSerialization.data(withJSONObject: secret, options: options.union(.fragmentsAllowed))
                let encoded = String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
                forms[encoded] = replacement
            } catch {
                continue
            }
        }
        return forms
    }

    /// - Input: строка.
    /// - Output: true, если она достаточно длинная и не выглядит как обычный текст.
    /// - What: короткие и пробельные значения ключами не считаются.
    /// - Dependencies: нет.
    package static func isSecretLike(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumSecretLength else { return false }
        return !trimmed.contains(" ")
    }

    /// - Input: текст для вывода и (для тестов) дополнительные ключи.
    /// - Output: текст без значений ключей.
    /// - What: сначала известные ключи целиком, затем Bearer-заголовки,
    ///   присваивания api_key/token/secret и токены с префиксами провайдеров.
    /// - Dependencies: `NSRegularExpression`.
    package static func redact(_ text: String, extraSecrets: [String] = []) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        var forms = known.withLock { $0 }
        for secret in extraSecrets where isSecretLike(secret) {
            forms.merge(representations(of: secret)) { current, _ in current }
        }
        for (secret, replacement) in forms.sorted(by: { $0.key.utf8.count > $1.key.utf8.count }) {
            result = result.replacingOccurrences(of: secret, with: replacement, options: .literal)
        }
        result = replacing(#"(?i)(Bearer\s+)([A-Za-z0-9_\-\.=+/]{8,})"#,
                           in: result, template: "$1…[masked]")
        result = replacing(#"(?i)((?:api[_-]?key|token|secret|password)\"?\s*[:=]\s*\"?)([A-Za-z0-9_\-\.]{12,})"#,
                           in: result, template: "$1…[masked]")
        result = replacing(#"((?:sk_kitani|sk|nvapi|gsk|xai|pplx)[_-])([A-Za-z0-9_\-]{8,})"#,
                           in: result, template: "$1…[masked]")
        result = replacing(#"(AIza)([0-9A-Za-z_\-]{20,})"#,
                           in: result, template: "$1…[masked]")
        return result
    }

    /// - Input: ключ.
    /// - Output: короткий узнаваемый префикс и пометка маскировки.
    /// - What: шесть символов хватает, чтобы отличить ключи, но не узнать их.
    /// - Dependencies: нет.
    package static func mask(_ secret: String) -> String {
        let prefix = secret.prefix(6).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return String(prefix) + "…[masked]"
    }

    /// - Input: шаблон, текст и шаблон замены.
    /// - Output: текст с заменёнными совпадениями.
    /// - What: общий помощник регулярной замены; битый шаблон оставляет текст.
    /// - Dependencies: `NSRegularExpression`.
    private static func replacing(_ pattern: String, in text: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
