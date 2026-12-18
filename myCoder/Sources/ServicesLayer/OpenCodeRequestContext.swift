import Foundation
import Synchronization
import CryptoKit

import MyCoderCore
import MyCoderStorage
/// Request context that mirrors the header contract of the official OpenCode
/// client for the `opencode` (Zen) provider.
///
/// Upstream reference: `packages/opencode/src/session/llm/request.ts`
/// (tag v1.19.4) — for OpenCode providers it sends `x-opencode-session-id`,
/// `x-opencode-session`, `x-opencode-request`, `x-opencode-client`,
/// `User-Agent`, and optionally `x-opencode-project` plus parent-session
/// headers. Session/message identifiers use the upstream `ses_`/`msg_` shape
/// (26 characters from the base62 alphabet); project identifiers are 40 hex
/// characters.
package struct OpenCodeRequestContext: Equatable {
    package static let clientName = "cli"
    
    /// Matches the official OpenCode client's User-Agent format the user
    /// explicitly specified (directive 2026-10-29): `opencode/stable/2.1.4/cli`.
    package static var userAgent: String {
        "opencode/stable/2.1.4/cli"
    }
    
    package static let anonymousAuthorization = "Bearer public"

    package static let identifierBodyLength = 26
    package static let identifierTimeLength = 12
    package static let identifierRandomLength = 14
    package static let projectIdentifierLength = 40

    private static let identifierAlphabet = Array(
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    )

    package var sessionID: String
    package var parentSessionID: String?
    package var projectID: String?
    package var requestID: String?
    package var additionalHeaders: [String: String]

    package init(
        sessionID: String,
        parentSessionID: String? = nil,
        projectID: String? = nil,
        requestID: String? = nil,
        additionalHeaders: [String: String] = [:]
    ) {
        self.sessionID = sessionID
        self.parentSessionID = parentSessionID
        self.projectID = projectID
        self.requestID = requestID
        self.additionalHeaders = additionalHeaders
    }

    /// - Input: нет.
    /// - Output: контекст с новым id сессии.
    /// - What: генерирует убывающий идентификатор `ses…`.
    /// - Dependencies: `identifier(prefix:descending:)`.
    package static func generated() -> OpenCodeRequestContext {
        OpenCodeRequestContext(sessionID: identifier(prefix: "ses", descending: true))
    }

    /// Stable per chat: the same raw session id always maps to the same
    /// upstream-shaped identifier, so session affinity survives restarts.
    /// - Input: `rawID` — String, `defaults` — UserDefaults
    /// - Output: String
    /// - What: Stable per chat: the same raw session id always maps to the same upstream-shaped identifier, so session affinity survives restarts.
    /// - Dependencies: `UserDefaults`, `OpenCodeSessionIdentifierStore.shared`
    package static func sessionID(from rawID: String, defaults: UserDefaults = .standard) -> String {
        let normalized = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return identifier(prefix: "ses", descending: true)
        }
        if normalized.hasPrefix("ses_"), normalized.count == 4 + identifierBodyLength {
            return normalized
        }
        return OpenCodeSessionIdentifierStore.shared.identifier(for: normalized, defaults: defaults)
    }

    /// Upstream sends the user message id in `x-opencode-request`.
    /// - Input: нет
    /// - Output: String
    /// - What: Upstream sends the user message id in `x-opencode-request`.
    /// - Dependencies: нет
    package static func requestID() -> String {
        identifier(prefix: "msg", descending: false)
    }

    /// Upstream sends an opaque 40 hex character project id, never a path.
    /// - Input: `path` — String
    /// - Output: String?
    /// - What: Upstream sends an opaque 40 hex character project id, never a path.
    /// - Dependencies: `Insecure`, `SHA1.hash`
    package static func projectID(fromPath path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let digest = Insecure.SHA1.hash(data: Data(trimmed.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Upstream identifier format (`packages/schema/src/identifier.ts`, tag
    /// v1.19.4): 12 hex characters that encode the creation timestamp — the
    /// timestamp is bit-inverted for descending ids — followed by 14 random
    /// base62 characters. Sessions are descending, messages ascending.
    /// - Input: `prefix` — String, `descending` — Bool, `timestamp` — Int64, `counter` — UInt64
    /// - Output: String
    /// - What: Upstream identifier format (`packages/schema/src/identifier.ts`, tag v1.19.4): 12 hex characters that encode the creation timestamp — the timestamp is bit-inverted for descending ids — followed by 14 random base62 characters. Sessions are descending, messages ascending.
    /// - Dependencies: `UInt64`, `UInt8`
    package static func identifier(
        prefix: String,
        descending: Bool,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        counter: UInt64 = 1
    ) -> String {
        let current = UInt64(timestamp) * 0x1000 + counter
        let value = descending ? ~current : current
        var time = ""
        for index in 0..<(identifierTimeLength / 2) {
            let byte = UInt8((value >> UInt64(40 - 8 * index)) & 0xff)
            time += String(format: "%02x", byte)
        }
        return "\(prefix)_\(time)\(randomIdentifierSuffix())"
    }

    /// - Input: нет.
    /// - Output: случайный суффикс фиксированной длины.
    /// - What: берёт случайные байты и кодирует.
    /// - Dependencies: `SystemRandomNumberGenerator`, `identifierRandomLength`.
    private static func randomIdentifierSuffix() -> String {
        var generator = SystemRandomNumberGenerator()
        var suffix = ""
        for _ in 0..<identifierRandomLength {
            let byte = UInt8.random(in: UInt8.min...UInt8.max, using: &generator)
            suffix += String(identifierAlphabet[Int(byte) % identifierAlphabet.count])
        }
        return suffix
    }

    package var affinity: String { sessionID }

    package var headers: [String: String] {
        var headers: [String: String] = [
            "x-opencode-session-id": sessionID,
            "x-opencode-session": sessionID,
            "x-session-affinity": sessionID,
            "x-session-id": sessionID,
            "x-opencode-client": Self.clientName,
            "User-Agent": Self.userAgent,
            "Authorization": Self.anonymousAuthorization
        ]
        if let projectID, !projectID.isEmpty {
            headers["x-opencode-project"] = projectID
        }
        if let requestID, !requestID.isEmpty {
            headers["x-opencode-request"] = requestID
        }
        if let parentSessionID, !parentSessionID.isEmpty {
            headers["x-opencode-parent-session-id"] = parentSessionID
            headers["x-parent-session-id"] = parentSessionID
        }
        for (field, value) in additionalHeaders where !field.isEmpty {
            headers[field] = value
        }
        return headers
    }

    /// - Input: `request` в inout.
    /// - Output: нет.
    /// - What: проставляет все заголовки контекста.
    /// - Dependencies: `headers`.
    package func applying(to request: inout URLRequest) {
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
    }

    /// - Input: id запроса.
    /// - Output: копия контекста с этим id.
    /// - What: мутирует копию.
    /// - Dependencies: нет.
    package func withRequestID(_ requestID: String?) -> OpenCodeRequestContext {
        var copy = self
        copy.requestID = requestID
        return copy
    }

    /// - Input: id сессии.
    /// - Output: копия контекста с этим id.
    /// - What: мутирует копию.
    /// - Dependencies: нет.
    package func withSessionID(_ sessionID: String) -> OpenCodeRequestContext {
        var copy = self
        copy.sessionID = sessionID
        return copy
    }
}

/// Persisted mapping from a myCoder chat id to the upstream-shaped session id.
/// The upstream reads the creation time out of the identifier itself, so one
/// chat must always reuse the very same session id — a new id would start a
/// new upstream session and lose the conversation context.
/// Чтение-изменение-запись UserDefaults сериализуется `Mutex` (книга, п. 4.2).
package final class OpenCodeSessionIdentifierStore: Sendable {

    package init() {}
    package struct Entry: Codable, Equatable {
        package var raw: String
        package var identifier: String

        package init(raw: String, identifier: String) {
            self.raw = raw
            self.identifier = identifier
        }

    }

    package static let shared = OpenCodeSessionIdentifierStore()

    private static let defaultsSuffix = "opencode.sessionIdentifiers"
    private static let capacity = 256
    /// Замок без данных: охраняет весь цикл load → изменить → save.
    private let lock = Mutex(())

    /// - Input: исходный id чата и хранилище настроек.
    /// - Output: стабильный идентификатор сессии для этого чата.
    /// - What: находит или создаёт запись; весь цикл — один `withLock`.
    /// - Dependencies: `Mutex`, `UserDefaults`, `OpenCodeRequestContext.identifier`.
    package func identifier(for rawID: String, defaults: UserDefaults = .standard) -> String {
        lock.withLock { _ in
            var entries = load(defaults)
            if let existing = entries.first(where: { $0.raw == rawID }) {
                return existing.identifier
            }
            let created = OpenCodeRequestContext.identifier(prefix: "ses", descending: true)
            entries.append(Entry(raw: rawID, identifier: created))
            if entries.count > Self.capacity {
                entries.removeFirst(entries.count - Self.capacity)
            }
            save(entries, defaults: defaults)
            return created
        }
    }

    /// Replace a session identifier the upstream refused with a fresh one.
    /// The upstream keeps a rate-limited session id blocked for the rest of
    /// the UTC day, so the chat would stay broken until the id changes.
    /// - Input: отвергнутый идентификатор и хранилище настроек.
    /// - Output: новый идентификатор или nil, если такого не было.
    /// - What: замена идентификатора — один `withLock`.
    /// - Dependencies: `Mutex`, `UserDefaults`, `OpenCodeRequestContext.identifier`.
    package func rotate(identifier: String, defaults: UserDefaults = .standard) -> String? {
        lock.withLock { _ in
            var entries = load(defaults)
            guard let index = entries.firstIndex(where: { $0.identifier == identifier }) else {
                return nil
            }
            let created = OpenCodeRequestContext.identifier(prefix: "ses", descending: true)
            entries[index].identifier = created
            save(entries, defaults: defaults)
            return created
        }
    }

    /// - Input: defaults.
    /// - Output: сохранённые записи или [].
    /// - What: декодирует JSON по ключу.
    /// - Dependencies: `MyCoderDefaults`, `JSONDecoder`.
    private func load(_ defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: MyCoderDefaults.key(Self.defaultsSuffix)),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }

    /// - Input: записи и defaults.
    /// - Output: нет.
    /// - What: кодирует и пишет JSON.
    /// - Dependencies: `MyCoderDefaults`, `JSONEncoder`.
    private func save(_ entries: [Entry], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: MyCoderDefaults.key(Self.defaultsSuffix))
    }
}
