import Foundation

import MyCoderCore
import MyCoderStorage
/// Решение о том, что делать с попапом:
/// - `.loadInPlace(url)` — грузить по этому URL в текущей вкладке;
/// - `.adoptNewView` — проигнорировать/открыть пустую вкладку (нет URL);
/// - `.showInWindow(url)` — открыть в отдельном видимом окне браузера
///   (identity-провайдеры: OAuth-окна, иначе затирается вендорская страница).
package enum WebPopupAction: Equatable {
    case loadInPlace(String)
    case adoptNewView
    case showInWindow(String)
}

/// Чистая политика работы с попапами (без зависимости от WebKit).
package enum WebPopupPolicy {

    /// Хосты identity-провайдеров, чьи попапы должны открываться в окне.
    package static let oauthHostSuffixes: [String] = [
        "accounts.google.com",
        "appleid.apple.com",
        "login.microsoftonline.com",
    ]

    /// - Input: URL-строка или nil.
    /// - Output: true, если хост относится к OAuth-доменам.
    /// - What: сравнивает host с суффиксами из `oauthHostSuffixes`.
    /// - Dependencies: `oauthHostSuffixes`.
    package static func isOAuthURL(_ url: String?) -> Bool {
        guard let url,
              let host = URL(string: url)?.host?.lowercased() else {
            return false
        }
        if oauthHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return true
        }
        // Auth0-тенанты: <tenant>.auth0.com
        return host.hasSuffix(".auth0.com")
    }

    /// - Input: URL запроса или nil.
    /// - Output: действие с попапом.
    /// - What: классифицирует URL запроса: пустой даёт `.adoptNewView`, дальше решают схема и OAuth-домены.
    /// - Dependencies: `isOAuthURL`, `WebPopupAction`.
    package static func popupAction(requestURL: String?) -> WebPopupAction {
        guard let raw = requestURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return .adoptNewView
        }
        guard let url = URL(string: raw), url.scheme != nil else {
            return .adoptNewView
        }
        if isOAuthURL(raw) {
            return .showInWindow(raw)
        }
        return .loadInPlace(raw)
    }

    /// - Input: `defaultText`.
    /// - Output: текст или пустая строка.
    /// - What: снимает опциональность с дефолтного ответа.
    /// - Dependencies: нет.
    package static func promptResponse(defaultText: String?) -> String {
        defaultText ?? ""
    }
}
