import Foundation

/// HTTP-запрос локального API, прошедший все проверки заголовков
/// (адресат, токен, длина тела) и готовый к маршрутизации.
package struct APIParsedRequest: Equatable, Sendable {
    /// HTTP-метод из строки запроса (`GET`, если строка пуста).
    package let method: String
    /// Путь без query.
    package let path: String
    /// Query без ведущего `?`; пусто, если его нет.
    package let query: String
    /// Тело ровно в `Content-Length` байт, декодированное как UTF-8.
    package let body: String
}

/// Итог приёма накопленных байтов запроса — до маршрутизации и без сети.
package enum APIRequestIntake: Equatable, Sendable {
    /// Заголовки или тело ещё не дочитаны: читать дальше, а если клиент уже закрыл запись — закрыть соединение без ответа.
    case needMoreData
    /// Запрос отклонён до роутера: отправить этот ответ и закрыть соединение.
    case reject(String)
    /// Все проверки пройдены: передать запрос в `performRoutedRequest`.
    case route(APIParsedRequest)
}

extension MyCoderAPIServer {
    /// Предел буфера одного запроса (заголовки и тело вместе).
    package static let maxRequestBytes = 4 * 1024 * 1024

    /// Решает судьбу накопленных байтов HTTP-запроса: без сети, без роутера и без `routeObserver`.
    ///
    /// - Input: `buffer` — все полученные байты запроса; `serverPort` — фактический порт слушателя (0 — ещё неизвестен).
    /// - Output: `.needMoreData`, `.reject(ответ)` или `.route(запрос)`.
    /// - What: проверки идут в фиксированном порядке: буфер больше `maxRequestBytes` — 413; нет конца заголовков `\r\n\r\n` — читать дальше; адресат `checkRequestOrigin` (аудит 8.3, DNS-rebinding) — 400/403; токен `isAuthorized` по заголовкам, до тела (аудит C4) — 401; отрицательный `Content-Length` (аудит C1) — 400; тело короче `Content-Length` — читать дальше; затем разбор строки запроса. Единственный путь к обработчикам — `.route`: отклонённый запрос до роутера не доходит. Индексы `Data` берутся от диапазонов, поэтому срез с ненулевым `startIndex` тоже разбирается верно.
    /// - Dependencies: `maxRequestBytes`, `payloadTooLarge`, `checkRequestOrigin`, `originRejectedResponse`, `isAuthorized`, `apiToken`, `unauthorizedResponse`, `contentLength(in:)`, `badContentLengthResponse`, `parseRequestLine`.
    package func intakeRequest(_ buffer: Data, serverPort: Int) -> APIRequestIntake {
        guard buffer.count <= Self.maxRequestBytes else { return .reject(payloadTooLarge()) }
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return .needMoreData }
        let header = String(decoding: buffer[buffer.startIndex..<headerRange.lowerBound], as: UTF8.self)
        let originCheck = Self.checkRequestOrigin(header: header, serverPort: serverPort)
        guard originCheck == .allowed else { return .reject(originRejectedResponse(originCheck)) }
        guard Self.isAuthorized(header: header, expected: apiToken) else { return .reject(unauthorizedResponse()) }
        let contentLength = Self.contentLength(in: header)
        guard contentLength >= 0 else { return .reject(badContentLengthResponse()) }
        let bodyBytes = buffer[headerRange.upperBound...]
        guard bodyBytes.count >= contentLength else { return .needMoreData }
        let body = String(decoding: bodyBytes.prefix(contentLength), as: UTF8.self)
        let target = Self.parseRequestLine(header)
        return .route(APIParsedRequest(method: target.method, path: target.path, query: target.query, body: body))
    }

    /// Разбирает строку запроса на метод, путь и query.
    ///
    /// - Input: `header` — текст заголовков, первая строка — строка запроса.
    /// - Output: метод (`GET`, если строка пуста), путь (`/`, если его нет) и query без `?`.
    /// - What: строка делится по пробелам; мусорная строка без пробелов становится методом с путём `/` и дальше уходит в 404 роутера.
    /// - Dependencies: нет.
    package static func parseRequestLine(_ header: String) -> (method: String, path: String, query: String) {
        let requestLine = header.components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.components(separatedBy: " ")
        let method = parts.first ?? "GET"
        let rawPath = parts.count > 1 ? parts[1] : "/"
        guard let queryStart = rawPath.firstIndex(of: "?") else { return (method, rawPath, "") }
        let path = String(rawPath[..<queryStart])
        let query = String(rawPath[rawPath.index(after: queryStart)...])
        return (method, path, query)
    }

    /// Исполняет запрос, прошедший `intakeRequest`.
    ///
    /// - Input: `request` — содержимое `.route`.
    /// - Output: полный текст HTTP-ответа маршрута.
    /// - What: сообщает тестовому наблюдателю `routeObserver` (метод, путь) и вызывает `routeRequest`. Приём вызывает её только для `.route`, поэтому отклонённый запрос сюда не попадает.
    /// - Dependencies: `routeObserver`, `routeRequest`.
    package func performRoutedRequest(_ request: APIParsedRequest) async -> String {
        routeObserver?(request.method, request.path)
        return await routeRequest(method: request.method, path: request.path, body: request.body, query: request.query)
    }

    /// Формирует ответ 413 для слишком большого запроса.
    ///
    /// - Input: нет.
    /// - Output: строка HTTP-ответа `413 Payload Too Large` с JSON-ошибкой.
    /// - What: статический текст про лимит 4 МБ (`maxRequestBytes`).
    /// - Dependencies: нет.
    package func payloadTooLarge() -> String {
        "HTTP/1.1 413 Payload Too Large\r\nContent-Type: application/json\r\n\r\n{\"error\":\"request body exceeds 4 MB\"}"
    }
}
