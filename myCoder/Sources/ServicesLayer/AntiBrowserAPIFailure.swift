import Foundation

/// Разбор неуспешного ответа REST API движка AntiBrowser.
///
/// Раньше мост превращал любой не-200 ответ в безликую ошибку «API <код>»,
/// и вызывающий не мог отличить «вкладки нет» от «токен устарел» от
/// настоящего отказа. Из-за этого скринкаст (CHROMECAST) молча крутил
/// неудачные запросы вечно: после перезапуска движка вкладка чата исчезала
/// (`400 {"error":"no_tab"}`), а токен в профиле менялся (`401`), и кадр
/// не приходил никогда (owner report 2026-12-15, пустые превью и «Local file»).
///
/// Чистая логика: на входе статус и тело ответа, на выходе — код, текст и
/// признаки восстановимых отказов. Сетевого кода и состояния нет.
package struct AntiBrowserAPIFailure: Equatable, Sendable {
    /// Ключ `userInfo` ошибки моста, под которым лежит сам отказ.
    package static let userInfoKey = "AntiBrowserAPIFailure"

    /// HTTP-статус ответа.
    package let status: Int
    /// Машинный код движка: строка `error` или поле `error.code`.
    package let engineCode: String?
    /// Человекочитаемый текст: `error.message`, строка `error` или сырое тело.
    package let message: String

    /// - Input: HTTP-статус и сырое тело ответа.
    /// - Output: разобранный отказ.
    /// - What: `error` движка бывает строкой (`{"error":"no_tab"}`) или
    ///   словарём (`{"error":{"code":…,"message":…}}`); текст берётся из
    ///   `message`, затем из строки `error`, иначе — тело целиком (UTF-8)
    ///   или пустая строка, как и прежде.
    /// - Dependencies: `JSONSerialization`.
    package init(status: Int, body: Data) {
        self.status = status
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let raw = String(data: body, encoding: .utf8) ?? ""
        switch json?["error"] {
        case let code as String:
            engineCode = code
            message = code
        case let detail as [String: Any]:
            engineCode = detail["code"] as? String
            message = (detail["message"] as? String) ?? raw
        default:
            engineCode = nil
            message = raw
        }
    }

    /// Текст ошибки для пользователя и лога (формат прежний: «API 500: …»).
    package var description: String {
        "API \(status): \(message)"
    }

    /// Вкладки с этим `tab_key` в движке нет: её закрыли или движок
    /// перезапустился. Восстановимо — вкладку можно создать заново.
    package var isMissingTab: Bool {
        guard status == 400 || status == 404 else { return false }
        return Self.mentionsMissingTab(engineCode) || Self.mentionsMissingTab(message)
    }

    /// Движок отверг токен: после перезапуска он мог записать в профиль
    /// новый. Восстановимо — токен перечитывается из `Local State`.
    package var isUnauthorized: Bool {
        status == 401 || status == 403
    }

    /// - Input: код или текст ошибки движка.
    /// - Output: true, если это «нет вкладки».
    /// - What: движок отвечает `no_tab`; текст сравнивается без регистра.
    /// - Dependencies: нет.
    private static func mentionsMissingTab(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.lowercased().contains("no_tab")
    }
}
