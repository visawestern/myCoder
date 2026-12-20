import Foundation
import Synchronization
import Network

import MyCoderCore
import MyCoderStorage
/// Список прокси для запросов к моделям (owner 2026-12-13): настройка
/// «HTTP-прокси» раньше сохранялась и нигде не применялась. Теперь это
/// список, по одному прокси в строке; запросы к облачным моделям идут по
/// кругу через разные прокси, упавший прокси пропускается минуту, локальные
/// модели (localhost, 127.0.0.1, *.local) всегда идут напрямую.
package struct ModelProxyEndpoint: Hashable, Sendable {
    package enum Kind: String, Sendable { case http, https, socks5 }
    package let kind: Kind
    package let host: String
    package let port: Int
    package let user: String?
    package let password: String?

    /// Подпись без логина и пароля: для лога и подсказок.
    package var label: String { "\(kind.rawValue)://\(host):\(port)" }
}

package enum ModelProxyLogic {
    /// - Input: текст настройки: прокси через перевод строки, запятую или
    ///   точку с запятой; `#` — комментарий до конца строки.
    /// - Output: распознанные прокси в порядке списка, без повторов.
    /// - What: неверные строки пропускаются, а не роняют весь список.
    /// - Dependencies: `endpoint(from:)`.
    package static func parse(_ text: String) -> [ModelProxyEndpoint] {
        var result: [ModelProxyEndpoint] = []
        for line in text.components(separatedBy: .newlines) {
            let body = line.components(separatedBy: "#").first ?? ""
            let entries = body.split(whereSeparator: { ",;".contains($0) })
            for entry in entries {
                if let endpoint = endpoint(from: String(entry)), !result.contains(endpoint) {
                    result.append(endpoint)
                }
            }
        }
        return result
    }

    /// - Input: одна запись: `host:port`, `http://…`, `https://…`,
    ///   `socks5://…`, по желанию `user:pass@`.
    /// - Output: прокси или nil для неверной записи.
    /// - What: без схемы — http; без порта — 8080 для http, 443 для
    ///   https, 1080 для socks5.
    /// - Dependencies: `URLComponents`.
    package static func endpoint(from entry: String) -> ModelProxyEndpoint? {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespaces) == nil else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://" + trimmed
        guard let parts = URLComponents(string: withScheme),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host, !host.isEmpty else { return nil }
        let kind: ModelProxyEndpoint.Kind
        switch scheme {
        case "http": kind = .http
        case "https": kind = .https
        case "socks5", "socks", "socks5h": kind = .socks5
        default: return nil
        }
        let defaultPort: Int
        switch kind {
        case .http: defaultPort = 8080
        case .https: defaultPort = 443
        case .socks5: defaultPort = 1080
        }
        let port = parts.port ?? defaultPort
        guard (1...65_535).contains(port) else { return nil }
        let user = parts.user?.removingPercentEncoding ?? parts.user
        let password = parts.password?.removingPercentEncoding ?? parts.password
        return ModelProxyEndpoint(kind: kind, host: host, port: port,
                                  user: user?.isEmpty == true ? nil : user,
                                  password: password)
    }

    /// - Input: адрес запроса.
    /// - Output: true, если запрос идёт через прокси.
    /// - What: локальные адреса (localhost, 127.*, ::1, 0.0.0.0, *.local)
    ///   — это локальные модели и свой сервер, им прокси не нужен.
    /// - Dependencies: нет.
    package static func usesProxy(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host == "::1" || host == "0.0.0.0" { return false }
        if host.hasPrefix("127.") || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return false
        }
        return true
    }

    /// - Input: прокси.
    /// - Output: настройка прокси для `URLSessionConfiguration`.
    /// - What: http — туннель CONNECT, https — CONNECT поверх TLS к прокси,
    ///   socks5 — SOCKS v5; логин и пароль передаются прокси.
    /// - Dependencies: Network (`ProxyConfiguration`).
    package static func configuration(for endpoint: ModelProxyEndpoint) -> ProxyConfiguration? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { return nil }
        let target = NWEndpoint.hostPort(host: NWEndpoint.Host(endpoint.host), port: port)
        var proxy: ProxyConfiguration
        switch endpoint.kind {
        case .http:
            proxy = ProxyConfiguration(httpCONNECTProxy: target)
        case .https:
            proxy = ProxyConfiguration(httpCONNECTProxy: target, tlsOptions: NWProtocolTLS.Options())
        case .socks5:
            proxy = ProxyConfiguration(socksv5Proxy: target)
        }
        if let user = endpoint.user {
            proxy.applyCredential(username: user, password: endpoint.password ?? "")
        }
        return proxy
    }
}

/// Круговой выбор прокси и кэш сессий URLSession по прокси.
/// Всё изменяемое состояние под одним `Mutex` (книга, п. 4.2).
package final class ModelProxyRotation: Sendable {
    /// Общий экземпляр процесса (книга, п. 3.4): HTTP-прокси — настройка
    /// приложения, а кэш `URLSession` по прокси переиспользуют все транспорты;
    /// отдельные экземпляры дробили бы ротацию и пулы соединений.
    package static let shared = ModelProxyRotation(text: AppSettings.load().httpProxy)
    /// Сколько секунд пропускается прокси, на котором запрос упал.
    package static let cooldown: TimeInterval = 60

    private struct SessionKey: Hashable, Sendable {
        let endpoint: ModelProxyEndpoint
        let requestTimeout: TimeInterval
        let resourceTimeout: TimeInterval
    }

    private struct State: Sendable {
        var text: String
        var endpoints: [ModelProxyEndpoint]
        var cursor = 0
        var failedUntil: [ModelProxyEndpoint: Date] = [:]
        var sessions: [SessionKey: URLSession] = [:]
    }

    private let state: Mutex<State>

    /// - Input: текст настройки. - Output: экземпляр. - What: разбирает
    ///   список. - Dependencies: `ModelProxyLogic.parse`.
    package init(text: String) {
        state = Mutex(State(text: text, endpoints: ModelProxyLogic.parse(text)))
    }

    /// Текущий список прокси.
    package var currentEndpoints: [ModelProxyEndpoint] {
        state.withLock { $0.endpoints }
    }

    /// - Input: новый текст настройки.
    /// - Output: нет.
    /// - What: при изменении списка сбрасывает очередь, отметки об ошибках
    ///   и кэш сессий; новые запросы сразу идут по новому списку. Сброс —
    ///   одна операция `withLock`, старые сессии закрываются вне замка.
    /// - Dependencies: `ModelProxyLogic.parse`, `Mutex`.
    package func update(text newText: String) {
        let old = state.withLock { state -> [URLSession] in
            guard newText != state.text else { return [] }
            state.text = newText
            state.endpoints = ModelProxyLogic.parse(newText)
            state.cursor = 0
            state.failedUntil = [:]
            let old = Array(state.sessions.values)
            state.sessions = [:]
            return old
        }
        old.forEach { $0.finishTasksAndInvalidate() }
    }

    /// - Input: адрес запроса и текущее время.
    /// - Output: следующий прокси по кругу или nil (напрямую).
    /// - What: пропускает прокси, упавшие меньше `cooldown` назад; если
    ///   упали все, берёт следующий по кругу — прямой выход мог быть
    ///   именно тем, от чего прокси защищают. Выбор и сдвиг курсора — один
    ///   `withLock`.
    /// - Dependencies: `ModelProxyLogic.usesProxy`, `Mutex`.
    package func next(for url: URL, now: Date = Date()) -> ModelProxyEndpoint? {
        guard ModelProxyLogic.usesProxy(url) else { return nil }
        return state.withLock { state -> ModelProxyEndpoint? in
            let endpoints = state.endpoints
            guard !endpoints.isEmpty else { return nil }
            for offset in 0..<endpoints.count {
                let candidate = endpoints[(state.cursor + offset) % endpoints.count]
                if let until = state.failedUntil[candidate], until > now { continue }
                state.cursor = (state.cursor + offset + 1) % endpoints.count
                return candidate
            }
            let fallback = endpoints[state.cursor % endpoints.count]
            state.cursor = (state.cursor + 1) % endpoints.count
            return fallback
        }
    }

    /// - Input: прокси, на котором запрос не дошёл, и время.
    /// - Output: нет.
    /// - What: прокси пропускается `cooldown` секунд.
    /// - Dependencies: `Mutex`, `AppLog`.
    package func markFailed(_ endpoint: ModelProxyEndpoint, now: Date = Date()) {
        state.withLock { $0.failedUntil[endpoint] = now.addingTimeInterval(Self.cooldown) }
        AppLog.append("🌐 model proxy failed, skipped for \(Int(Self.cooldown)) s: \(endpoint.label)")
    }

    /// - Input: адрес запроса и лимиты времени.
    /// - Output: сессия через следующий прокси и сам прокси, или nil —
    ///   тогда вызывающий идёт напрямую своей сессией.
    /// - What: сессии кэшируются по прокси и лимитам, чтобы не создавать
    ///   новую на каждый запрос; поиск и вставка — один `withLock`.
    /// - Dependencies: `next(for:)`, `ModelProxyLogic.configuration`, `Mutex`.
    package func session(for url: URL,
                 requestTimeout: TimeInterval,
                 resourceTimeout: TimeInterval) -> (session: URLSession, endpoint: ModelProxyEndpoint)? {
        guard let endpoint = next(for: url),
              let proxy = ModelProxyLogic.configuration(for: endpoint) else { return nil }
        let key = SessionKey(endpoint: endpoint, requestTimeout: requestTimeout,
                             resourceTimeout: resourceTimeout)
        let session = state.withLock { state -> URLSession in
            if let cached = state.sessions[key] { return cached }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = requestTimeout
            config.timeoutIntervalForResource = resourceTimeout
            config.proxyConfigurations = [proxy]
            let session = URLSession(configuration: config)
            state.sessions[key] = session
            return session
        }
        return (session, endpoint)
    }
}
