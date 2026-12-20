import Foundation
import Security

import MyCoderCore
import MyCoderStorage
/// Токен локального REST API (127.0.0.1:8766).
///
/// Без него любая веб-страница могла POST'ом на localhost (CSRF) выполнить
/// мутирующее действие (`ceo.approval.resolve`, `remote.server.start`, …).
/// Токен — 256 случайных бит в base64url, создаётся при первом старте в
/// `~/.mycoder/api-token` с правами 0600 и переиспользуется между запусками.
/// `MYCODER_API_TOKEN` переопределяет его (тесты/CI) — тогда файл не пишется.
///
/// Клиенты шлют `X-MyCoder-Token: <token>` или `Authorization: Bearer <token>`:
/// `curl -H "X-MyCoder-Token: $(cat ~/.mycoder/api-token)" http://127.0.0.1:8766/api/state`
package enum MyCoderAPIToken {
    package static let fileName = "api-token"
    package static let headerName = "X-MyCoder-Token"
    package static let environmentKey = "MYCODER_API_TOKEN"

    /// Путь к файлу токена API.
    ///
    /// - Input: `homeDirectory` — домашний каталог пользователя.
    /// - Output: URL `<appDir>/api-token` (обычно `~/.mycoder/api-token`).
    /// - What: склеивает каталог приложения и `fileName`; сам файл не читает и не создаёт.
    /// - Dependencies: `MyCoderPaths.appDir`.
    package static func fileURL(homeDirectory: URL) -> URL {
        MyCoderPaths.appDir(homeDirectory: homeDirectory).appendingPathComponent(fileName)
    }

    /// 32 случайных байта (SecRandomCopyBytes) в base64url без паддинга.
    /// - Input: нет
    /// - Output: String
    /// - What: 32 случайных байта (SecRandomCopyBytes) в base64url без паддинга.
    /// - Dependencies: `UInt8`, `SecRandomCopyBytes`, `SystemRandomNumberGenerator`, `UInt8.random`
    package static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Запасной путь — системный CSPRNG через SystemRandomNumberGenerator.
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &rng) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    package enum TokenError: Error {
        case cannotCreate(path: String, errno: Int32)
    }

    /// Возвращает токен: из окружения, из файла, либо создаёт новый файл.
    ///
    /// Файл создаётся через `open(O_CREAT|O_EXCL, 0600)`, поэтому даже
    /// мгновение он не бывает читаем другими пользователями; гонка двух
    /// процессов разрешается в пользу уже созданного файла.
    /// - Input: `homeDirectory` — URL, `environment` — [String: String]
    /// - Output: String
    /// - What: Возвращает токен: из окружения, из файла, либо создаёт новый файл.
    /// - Dependencies: `FileManager.default`, `ProcessInfo.processInfo`, `O_WRONLY`, `O_CREAT`, `O_EXCL`, `EEXIST`
    package static func loadOrCreate(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        if let override = environment[environmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        let url = fileURL(homeDirectory: homeDirectory)
        if let existing = readToken(at: url) {
            tightenPermissions(at: url)
            return existing
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let token = generate()
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd < 0 {
            let code = errno
            if code == EEXIST, let raced = readToken(at: url) {
                tightenPermissions(at: url)
                return raced
            }
            if code == EEXIST {
                // Пустой/битый файл: перезаписываем его своим токеном.
                try Data((token + "\n").utf8).write(to: url, options: .atomic)
                tightenPermissions(at: url)
                return token
            }
            throw TokenError.cannotCreate(path: url.path, errno: code)
        }
        let bytes = Array((token + "\n").utf8)
        _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        tightenPermissions(at: url)
        return token
    }

    /// Читает токен из файла.
    ///
    /// - Input: `url` — файл токена.
    /// - Output: обрезанная по пробелам строка токена или nil.
    /// - What: nil при отсутствии файла, нечитаемом файле или пустом содержимом.
    /// - Dependencies: `Data(contentsOf:)`.
    private static func readToken(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let value = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Выставляет файлу токена права 0600.
    ///
    /// - Input: `url` — файл токена.
    /// - Output: нет (ошибки игнорируются).
    /// - What: вызывается после чтения/создания, чтобы токен не читали другие пользователи.
    /// - Dependencies: `FileManager.setAttributes`.
    private static func tightenPermissions(at url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Итог проверки адресата запроса к локальному REST API (аудит 8.3,
/// DNS-rebinding): браузерная страница чужого сайта не должна доходить до
/// маршрутов, даже если каким-то образом знает токен.
package enum APIRequestOriginCheck: Equatable, Sendable {
    /// `Host` — loopback-адрес сервера, `Origin` нет или он равен самому серверу.
    case allowed
    /// `Host` отсутствует, пуст или повторён — 400 (RFC 9112 §3.2).
    case malformedHost
    /// `Host` — чужое имя или чужой порт (признак DNS-rebinding) — 403.
    case foreignHost
    /// `Origin` браузера не равен самому серверу или повторён — 403.
    case foreignOrigin
}

extension MyCoderAPIServer {
    /// Значение заголовка (регистр имени не важен; первое совпадение).
    /// - Input: `name` — String, `header` — String
    /// - Output: String?
    /// - What: Значение заголовка (регистр имени не важен; первое совпадение).
    /// - Dependencies: нет
    package static func apiHeaderValue(_ name: String, in header: String) -> String? {
        let wanted = name.lowercased()
        for line in header.components(separatedBy: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == wanted else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Проверяет токен запроса: `X-MyCoder-Token` или `Authorization: Bearer`.
    /// Сравнение — постоянное по времени (`RemoteMyCoderSession.isValidToken`).
    /// Пустой или отсутствующий ожидаемый токен — всегда отказ (fail closed).
    /// - Input: `header` — String, `expected` — String?
    /// - Output: Bool
    /// - What: Проверяет токен запроса: `X-MyCoder-Token` или `Authorization: Bearer`. Сравнение — постоянное по времени (`RemoteMyCoderSession.isValidToken`). Пустой или отсутствующий ожидаемый токен — всегда отказ (fail closed).
    /// - Dependencies: `MyCoderAPIToken.headerName`, `Authorization`, `RemoteMyCoderSession.isValidToken`
    package static func isAuthorized(header: String, expected: String?) -> Bool {
        guard let expected, !expected.isEmpty else { return false }
        var candidates: [String] = []
        if let direct = apiHeaderValue(MyCoderAPIToken.headerName, in: header) {
            candidates.append(direct)
        }
        if let auth = apiHeaderValue("Authorization", in: header) {
            let parts = auth.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "bearer" {
                candidates.append(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        var ok = false
        for candidate in candidates where !candidate.isEmpty {
            // Без short-circuit: проверяем все кандидаты одинаково.
            ok = RemoteMyCoderSession.isValidToken(candidate, expected: expected) || ok
        }
        return ok
    }

    /// Все значения заголовка (регистр имени не важен), в порядке появления.
    ///
    /// - Input: `name` — имя заголовка; `header` — текст заголовков вместе со строкой запроса.
    /// - Output: значения без обрамляющих пробелов; пусто, если заголовка нет.
    /// - What: в отличие от `apiHeaderValue` видит повторы — два `Host` или два `Origin` в одном запросе считаются подделкой.
    /// - Dependencies: нет.
    package static func apiHeaderValues(_ name: String, in header: String) -> [String] {
        let wanted = name.lowercased()
        var values: [String] = []
        for line in header.components(separatedBy: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == wanted else { continue }
            values.append(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return values
    }

    /// Проверяет, что запрос адресован именно локальному серверу, а не пришёл
    /// со страницы браузера (аудит 8.3, защита от DNS-rebinding).
    ///
    /// - Input: `header` — текст заголовков со строкой запроса; `serverPort` — фактический порт слушателя.
    /// - Output: `.allowed` или причина отказа.
    /// - What: достаёт все значения `Host` и `Origin` (с повторами) и передаёт решение чистой `checkRequestTarget`; правила описаны там.
    /// - Dependencies: `apiHeaderValues`, `checkRequestTarget`.
    package static func checkRequestOrigin(header: String, serverPort: Int) -> APIRequestOriginCheck {
        checkRequestTarget(
            hosts: apiHeaderValues("Host", in: header),
            origins: apiHeaderValues("Origin", in: header),
            serverPort: serverPort
        )
    }

    /// Решает, пускать ли запрос к маршрутам, по его `Host` и `Origin`
    /// (аудит 8.3, DNS-rebinding). Сеть и роутер не участвуют.
    ///
    /// - Input: `hosts` — все значения `Host` в порядке появления; `origins` — все значения `Origin`; `serverPort` — фактический порт слушателя (0 — ещё неизвестен).
    /// - Output: `.allowed`; `.malformedHost` (400) — `Host` нет, пуст или повторён; `.foreignHost` (403) — чужое имя или порт; `.foreignOrigin` (403) — чужой или повторённый `Origin`.
    /// - What: решение не зависит от HTTP-метода: у API нет «безопасных» запросов — GET тоже отдаёт состояние окна и переписку. Правила:
    ///   1. `Host` ровно один и равен `127.0.0.1`, `localhost` или `[::1]` (регистр не важен) с портом слушателя. Сервер не на 80 и `Host` без порта отклоняется: по RFC 9110 §7.2 запись без порта означает :80, то есть другой сервер; curl и URLSession на нестандартном порту всегда пишут порт. После DNS-rebinding браузер пишет в `Host` имя сайта злоумышленника — отказ даже с верным токеном.
    ///   2. `[::1]` оставлен: IP-литерал нельзя перепривязать через DNS, а слушатель принимает только IPv4 loopback — такой `Host` пишет лишь локальный клиент вручную. `localhost` браузеры и ОС всегда разрешают в loopback, владелец чужого домена им не управляет.
    ///   3. `Origin` шлют только браузеры. Нет `Origin` — запрос не из браузера (curl, скрипт, URLSession) — пропуск. Есть — допускается лишь собственный origin сервера `http://<loopback>:<порт>`: документ этого origin отдаёт только сам API, а он отдаёт JSON, а не страницы со скриптами, поэтому чужой код в этом origin не исполняется. `https://…` отклоняется: слушатель — обычный TCP без TLS, https-origin на этом порту не может быть им самим. `null` (sandbox-iframe, `file://`, редирект), чужой сайт, другой порт, путь после authority и повтор заголовка — отказ. Origin без порта совпадает с сервером только на порту 80.
    /// - Dependencies: `isLoopbackAuthority`.
    package static func checkRequestTarget(hosts: [String], origins: [String], serverPort: Int) -> APIRequestOriginCheck {
        guard hosts.count == 1, let host = hosts.first, !host.isEmpty else { return .malformedHost }
        // Порт по умолчанию (80) клиент в `Host` и браузер в `Origin` не пишут.
        let portlessIsServer = serverPort == 80
        guard isLoopbackAuthority(host, serverPort: serverPort, portlessIsServer: portlessIsServer) else {
            return .foreignHost
        }
        guard let origin = origins.first else { return .allowed }
        guard origins.count == 1 else { return .foreignOrigin }
        let scheme = "http://"
        let lowered = origin.lowercased()
        guard lowered.hasPrefix(scheme) else { return .foreignOrigin }
        let authority = String(lowered.dropFirst(scheme.count))
        return isLoopbackAuthority(authority, serverPort: serverPort, portlessIsServer: portlessIsServer)
            ? .allowed
            : .foreignOrigin
    }

    /// Разбирает `host[:port]` и сверяет его с loopback-адресом сервера.
    ///
    /// - Input: `authority` — значение `Host` или часть Origin после схемы; `serverPort` — фактический порт; `portlessIsServer` — считать ли запись без порта адресом сервера.
    /// - Output: true, только если хост — `127.0.0.1`, `localhost` или `[::1]` (без учёта регистра), а порт — десятичные цифры, равные `serverPort` (или порта нет и `portlessIsServer`).
    /// - What: строгий разбор без нормализации: путь, userinfo, пробелы, лишние двоеточия, точка в конце имени — отказ.
    /// - Dependencies: нет.
    package static func isLoopbackAuthority(_ authority: String, serverPort: Int, portlessIsServer: Bool) -> Bool {
        let lowered = authority.lowercased()
        let host: Substring
        let portText: Substring?
        if lowered.hasPrefix("[") {
            guard let close = lowered.firstIndex(of: "]") else { return false }
            host = lowered[...close]
            let rest = lowered[lowered.index(after: close)...]
            if rest.isEmpty {
                portText = nil
            } else {
                guard rest.hasPrefix(":") else { return false }
                portText = rest.dropFirst()
            }
        } else {
            let parts = lowered.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2, let first = parts.first else { return false }
            host = first
            portText = parts.count == 2 ? parts[1] : nil
        }
        guard ["127.0.0.1", "localhost", "[::1]"].contains(String(host)) else { return false }
        guard let portText else { return portlessIsServer }
        guard !portText.isEmpty, portText.count <= 5,
              portText.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(portText) else { return false }
        return serverPort > 0 && port == serverPort
    }

    /// Формирует ответ на запрос, отклонённый проверкой Host/Origin.
    ///
    /// - Input: `check` — итог `checkRequestOrigin` (не `.allowed`).
    /// - Output: HTTP-ответ: 400 при отсутствующем/повторном `Host`, 403 при чужом `Host` или `Origin`; JSON `{"ok":false,"error":…}`.
    /// - What: Content-Length считается по UTF-8 длине тела.
    /// - Dependencies: нет.
    package func originRejectedResponse(_ check: APIRequestOriginCheck) -> String {
        let status: String
        let error: String
        switch check {
        case .allowed, .malformedHost:
            status = "400 Bad Request"
            error = "missing or duplicate Host header"
        case .foreignHost:
            status = "403 Forbidden"
            error = "forbidden Host: the API answers only 127.0.0.1, localhost or [::1]"
        case .foreignOrigin:
            status = "403 Forbidden"
            error = "forbidden Origin: browser requests from other sites are rejected"
        }
        let body = #"{"ok":false,"error":"\#(error)"}"#
        return "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
    }

    /// Формирует ответ 401 для запроса без верного токена.
    ///
    /// - Input: нет.
    /// - Output: HTTP-ответ `401 Unauthorized` с `WWW-Authenticate: Bearer` и JSON-ошибкой.
    /// - What: Content-Length считается по UTF-8 длине тела.
    /// - Dependencies: нет.
    package func unauthorizedResponse() -> String {
        let body = #"{"ok":false,"error":"missing or invalid API token"}"#
        return "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nWWW-Authenticate: Bearer\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
    }

    /// Формирует ответ 400 для неверного `Content-Length`.
    ///
    /// - Input: нет.
    /// - Output: HTTP-ответ `400 Bad Request` с JSON-ошибкой `invalid Content-Length`.
    /// - What: Content-Length считается по UTF-8 длине тела.
    /// - Dependencies: нет.
    package func badContentLengthResponse() -> String {
        let body = #"{"ok":false,"error":"invalid Content-Length"}"#
        return "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
    }
}
