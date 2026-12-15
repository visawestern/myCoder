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

extension MyCoderAPIServer {
    /// Значение заголовка (регистр имени не важен; первое совпадение).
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
