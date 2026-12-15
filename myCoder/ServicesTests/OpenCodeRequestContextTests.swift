import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие OpenCodeRequestContext: идентификаторы, заголовки, store-маппинг.
@MainActor
@Suite("OpenCodeRequestContext — идентификаторы и заголовки")
struct OpenCodeRequestContextTests {

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "opencode-ctx-\(UUID().uuidString)")!
    }

    @Test("константы: userAgent/Authorization/размеры")
    func constants() {
        #expect(OpenCodeRequestContext.userAgent == "opencode/stable/2.1.4/cli")
        #expect(OpenCodeRequestContext.anonymousAuthorization == "Bearer public")
        #expect(OpenCodeRequestContext.identifierBodyLength == 26)
        #expect(OpenCodeRequestContext.projectIdentifierLength == 40)
    }

    @Test("identifier: префикс, длина времени 12 hex, суффикс 14")
    func identifierShape() {
        let id = OpenCodeRequestContext.identifier(prefix: "ses", descending: true, timestamp: 1_700_000_000_000, counter: 1)
        #expect(id.hasPrefix("ses_"))
        let body = String(id.dropFirst(4))
        #expect(body.count == 26)
        // Первые 12 — hex.
        let time = String(body.prefix(12))
        #expect(time.allSatisfy { $0.isHexDigit })
        let random = String(body.dropFirst(12))
        #expect(random.count == 14)
    }

    @Test("identifier: descending инвертирует время (разные значения)")
    func identifierDescending() {
        let up = OpenCodeRequestContext.identifier(prefix: "msg", descending: false, timestamp: 1_700_000_000_000, counter: 1)
        let down = OpenCodeRequestContext.identifier(prefix: "ses", descending: true, timestamp: 1_700_000_000_000, counter: 1)
        #expect(up != down)
    }

    @Test("sessionID: нормализация, passthrough ses_, генерация")
    func sessionIDCases() {
        let defaults = makeDefaults()
        let generated = OpenCodeRequestContext.sessionID(from: "", defaults: defaults)
        #expect(generated.hasPrefix("ses_"))
        #expect(generated.count == 4 + 26)
        let raw = "ses_" + String(repeating: "A", count: 26)
        #expect(OpenCodeRequestContext.sessionID(from: raw, defaults: defaults) == raw)
        // Стабильность для одного raw id.
        let a = OpenCodeRequestContext.sessionID(from: "chat-1", defaults: defaults)
        let b = OpenCodeRequestContext.sessionID(from: "chat-1", defaults: defaults)
        #expect(a == b)
        #expect(a.count == 4 + 26)
    }

    @Test("projectID: SHA1 (40 hex), nil для пустого")
    func projectIDCases() {
        let pid = OpenCodeRequestContext.projectID(fromPath: "/tmp/project")
        #expect(pid?.count == 40)
        #expect(pid == OpenCodeRequestContext.projectID(fromPath: "/tmp/project"))
        #expect(OpenCodeRequestContext.projectID(fromPath: "   ") == nil)
    }

    @Test("headers: полный набор, опциональные, дополнительные")
    func headersCases() {
        let ctx = OpenCodeRequestContext(
            sessionID: "ses_1",
            parentSessionID: "ses_parent",
            projectID: String(repeating: "a", count: 40),
            requestID: "msg_1",
            additionalHeaders: ["X-Extra": "1"]
        )
        let headers = ctx.headers
        #expect(headers["x-opencode-session-id"] == "ses_1")
        #expect(headers["x-opencode-session"] == "ses_1")
        #expect(headers["x-session-affinity"] == "ses_1")
        #expect(headers["x-session-id"] == "ses_1")
        #expect(headers["x-opencode-client"] == "cli")
        #expect(headers["User-Agent"] == "opencode/stable/2.1.4/cli")
        #expect(headers["Authorization"] == "Bearer public")
        #expect(headers["x-opencode-project"]?.count == 40)
        #expect(headers["x-opencode-request"] == "msg_1")
        #expect(headers["x-opencode-parent-session-id"] == "ses_parent")
        #expect(headers["x-parent-session-id"] == "ses_parent")
        #expect(headers["X-Extra"] == "1")
        // Без опциональных.
        let minimal = OpenCodeRequestContext(sessionID: "ses_1").headers
        #expect(minimal["x-opencode-project"] == nil)
        #expect(minimal["x-opencode-request"] == nil)
        #expect(minimal["x-opencode-parent-session-id"] == nil)
    }

    @Test("applying(to:): ставит заголовки в URLRequest")
    func applying() {
        var request = URLRequest(url: URL(string: "https://example.com")!)
        let ctx = OpenCodeRequestContext(sessionID: "ses_1")
        ctx.applying(to: &request)
        #expect(request.value(forHTTPHeaderField: "x-opencode-session-id") == "ses_1")
    }

    @Test("withRequestID/withSessionID: копии")
    func withVariants() {
        let ctx = OpenCodeRequestContext(sessionID: "ses_a")
        let withR = ctx.withRequestID("msg_9")
        #expect(withR.requestID == "msg_9")
        #expect(ctx.requestID == nil, "оригинал не меняется")
        let withS = ctx.withSessionID("ses_b")
        #expect(withS.sessionID == "ses_b")
        #expect(ctx.sessionID == "ses_a")
    }

    @Test("OpenCodeSessionIdentifierStore: identifier стабилен, rotate обновляет")
    func storeMapping() {
        let defaults = makeDefaults()
        // Используем свежий store-объект? shared хранит глобальное состояние
        // с .standard; здесь используем shared, но только через defaults suite.
        let a = OpenCodeSessionIdentifierStore.shared.identifier(for: "raw-1", defaults: defaults)
        let b = OpenCodeSessionIdentifierStore.shared.identifier(for: "raw-1", defaults: defaults)
        #expect(a == b)
        #expect(a.count == 4 + 26)
        let rotated = OpenCodeSessionIdentifierStore.shared.rotate(identifier: a, defaults: defaults)
        #expect(rotated != nil)
        #expect(rotated != a)
        let c = OpenCodeSessionIdentifierStore.shared.identifier(for: "raw-1", defaults: defaults)
        #expect(c == rotated, "после rotate маппинг обновлён")
        #expect(OpenCodeSessionIdentifierStore.shared.rotate(identifier: "ghost", defaults: defaults) == nil)
    }
}
