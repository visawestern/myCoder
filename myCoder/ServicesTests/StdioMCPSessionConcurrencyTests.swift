import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

/// Книга, п. 4.2: `StdioMCPSession` — одно из трёх оставшихся исключений
/// `@unchecked Sendable` (блокирующее ожидание ответа на `NSCondition`).
/// Тесты гоняют сессию против настоящего stdio-процесса: крошечного
/// sh-сервера, который отвечает на JSON-RPC по `id`.
@Suite("StdioMCPSession — исключение @unchecked (book 4.2)", .serialized, .timeLimit(.minutes(1)))
struct StdioMCPSessionConcurrencyTests {

    /// sh-сервер: на каждую строку с `id` — ответ с тем же `id`;
    /// `tools/call` возвращает текст `call-<id>`, уведомления без ответа.
    static let fakeServer = #"""
    while IFS= read -r line; do
      if [ -n "$MCP_TEST_LOG" ]; then printf '%s\n' "$line" >> "$MCP_TEST_LOG"; fi
      id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
      [ -z "$id" ] && continue
      case "$line" in
        *'"tools/list"'*|*'"tools\/list"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"echo","description":"e","inputSchema":{"type":"object"}}]}}\n' "$id" ;;
        *'"tools/call"'*|*'"tools\/call"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"call-%s"}]}}\n' "$id" "$id" ;;
        *) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
      esac
    done
    """#

    static func makeSession(script: String, timeout: TimeInterval = 10) throws -> StdioMCPSession {
        let entry = MCPServerEntry(id: "fake", name: "fake", command: "/bin/sh", isEnabled: true,
                                   args: ["-c", script])
        return try StdioMCPSession(server: entry, timeout: timeout)
    }

    @Test("Рукопожатие и tools/list через настоящий stdio-процесс")
    func listsTools() throws {
        let session = try Self.makeSession(script: Self.fakeServer)
        defer { session.terminate() }
        #expect(try session.listTools().map(\.name) == ["echo"])
    }

    @Test("50 вызовов с разных потоков: каждый получает ответ на свой id")
    func concurrentCallsRouteById() throws {
        let session = try Self.makeSession(script: Self.fakeServer)
        defer { session.terminate() }
        _ = try session.listTools()
        let answers = Mutex<[String]>([])
        let failures = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            do {
                let text = try session.callTool(name: "echo", arguments: [:])
                answers.withLock { $0.append(text) }
            } catch {
                failures.withLock { $0 += 1 }
            }
        }
        let all = answers.withLock { $0 }
        #expect(failures.withLock { $0 } == 0)
        #expect(all.count == 50)
        #expect(Set(all).count == 50, "два вызова получили один и тот же ответ")
        #expect(all.allSatisfy { $0.hasPrefix("call-") })
    }

    @Test("Молчащий сервер: вызов завершается ошибкой таймаута, а не висит")
    func silentServerTimesOut() throws {
        let session = try Self.makeSession(script: "cat > /dev/null", timeout: 0.3)
        defer { session.terminate() }
        do {
            _ = try session.listTools()
            Issue.record("молчащий сервер не может вернуть список тулов")
        } catch MCPCallError.timeout {
            // ожидаемо: таймаут, а не зависание
        } catch {
            Issue.record("ожидался таймаут, получено: \(error)")
        }
    }

    @Test("Terminating stdio wakes a blocked request and rejects new work without waiting for timeout")
    func terminateWakesPendingRequest() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-terminate-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let marker = scratch.appendingPathComponent("request-started")
        let script = #"""
        while IFS= read -r line; do
          case "$line" in
            *'"tools/call"'*|*'"tools\/call"'*) : > "$MCP_TERMINATE_MARKER" ;;
          esac
        done
        """#
        let entry = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
                                   args: ["-c", script], env: ["MCP_TERMINATE_MARKER": marker.path])
        let session = try StdioMCPSession(server: entry, timeout: 8)
        defer { session.terminate() }
        let completed = DispatchGroup()
        let results = Mutex<[MCPCallError]>([])
        completed.enter()
        DispatchQueue.global().async {
            defer { completed.leave() }
            do {
                _ = try session.callTool(name: "echo", arguments: [:])
            } catch let error as MCPCallError {
                results.withLock { $0.append(error) }
            } catch {
                Issue.record("Unexpected fixture error: \(error)")
            }
        }
        let startDeadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < startDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try #require(FileManager.default.fileExists(atPath: marker.path), "Fixture never read the request")

        session.terminate()
        let returned = completed.wait(timeout: .now() + 2)
        #expect(returned == .success, "Stopping a session must not keep a tool waiting for its provider timeout")
        if returned == .timedOut { _ = completed.wait(timeout: .now() + 9) }
        try #require(results.withLock { answers in
            guard answers.count == 1, case .notConnected = answers[0] else { return false }
            return true
        })
        #expect(!session.isAlive)
        let rejected = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            do {
                _ = try session.callTool(name: "echo", arguments: [:])
            } catch MCPCallError.notConnected {
                rejected.withLock { $0 += 1 }
            } catch {
                Issue.record("Closed-session work should report notConnected: \(error)")
            }
        }
        #expect(rejected.withLock { $0 } == 32)
        session.terminate() // Repeating Stop is harmless.
    }
}
