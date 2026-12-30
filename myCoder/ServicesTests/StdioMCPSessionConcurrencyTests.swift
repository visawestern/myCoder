import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

/// Книга, п. 4.2: проверяемый Sendable и передача ответа только своему запросу.
/// Тесты используют настоящие локальные stdio-процессы и JSON-RPC.
@Suite("StdioMCPSession — потоки и закрытие канала (книга 4.2)", .serialized, .timeLimit(.minutes(1)))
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
        // This fixture blocks in a synchronous RPC. Give it a dedicated
        // caller rather than competing for a global worker with other suites.
        let callerStarted = DispatchSemaphore(value: 0)
        completed.enter()
        Thread.detachNewThread {
            defer { completed.leave() }
            callerStarted.signal()
            do {
                _ = try session.callTool(name: "echo", arguments: [:])
            } catch let error as MCPCallError {
                results.withLock { $0.append(error) }
            } catch {
                Issue.record("Unexpected fixture error: \(error)")
            }
        }
        try #require(callerStarted.wait(timeout: .now() + 3) == .success,
                     "The fixture's dedicated caller did not start")
        let startDeadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < startDeadline {
            if completed.wait(timeout: .now() + 0.01) == .success { break }
        }
        try #require(FileManager.default.fileExists(atPath: marker.path),
                     "Fixture never read the request; early RPC errors: \(results.withLock { $0 })")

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

    @Test("Reply-channel EOF wakes the waiting request without accepting incomplete output",
          arguments: ["absent", "partial"])
    func peerClosesWithoutCompleteReply(mode: String) throws {
        let session = try Self.makeClosingSession(mode: mode)
        defer { session.terminate() }
        let start = ContinuousClock.now
        do {
            _ = try session.callTool(name: "echo", arguments: [:])
            Issue.record("EOF without a complete reply must not return success")
        } catch MCPCallError.notConnected {
            // The channel cannot deliver a response, even if the child is alive.
        } catch {
            Issue.record("Expected notConnected on EOF, got \(error)")
        }
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(2), "EOF must not wait for the configured 4-second response timeout")
        #expect(!session.isAlive)
    }

    @Test("The final complete reply survives EOF, then the session refuses new work")
    func lastCompleteReplyWinsOverPeerEOF() throws {
        let stopped = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-eof-stopped-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stopped) }
        let session = try Self.makeClosingSession(mode: "complete", stopMarker: stopped)
        defer { session.terminate() }
        #expect(try session.callTool(name: "echo", arguments: [:]) == "last")
        let deadline = ContinuousClock.now + .seconds(2)
        while session.isAlive, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try #require(!session.isAlive, "The closed reply channel must not be reusable")
        while !FileManager.default.fileExists(atPath: stopped.path), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: stopped.path), "The unusable child must be stopped")
        do {
            _ = try session.callTool(name: "next", arguments: [:])
            Issue.record("The session must refuse requests after its reply channel closes")
        } catch MCPCallError.notConnected {
            // Expected.
        } catch {
            Issue.record("Expected notConnected after EOF, got \(error)")
        }
    }

    @Test("A reply received before its request cannot satisfy that future request")
    func prematureReplyDoesNotReachFutureRequest() throws {
        let script = #"""
        import json, sys, time
        def reply(identifier, text):
            return {"jsonrpc":"2.0","id":identifier,"result":{"content":[{"type":"text","text":text}]}}
        first = json.loads(sys.stdin.readline())["id"]
        # Publish the premature reply before the first request is allowed to complete.
        print(json.dumps(reply(first + 1, "premature")), flush=True)
        print(json.dumps(reply(first, "first")), flush=True)
        second = json.loads(sys.stdin.readline())["id"]
        time.sleep(0.2)
        print(json.dumps(reply(second, "actual second")), flush=True)
        """#
        let entry = MCPServerEntry(id: "ordered-fixture", name: "ordered-fixture",
                                   command: "/usr/bin/python3", isEnabled: true, args: ["-c", script])
        let session = try StdioMCPSession(server: entry, timeout: 4)
        defer { session.terminate() }
        #expect(try session.callTool(name: "first", arguments: [:]) == "first")
        #expect(try session.callTool(name: "second", arguments: [:]) == "actual second")
    }

    @Test("1,000 concurrent tool calls each receive their exact response without loss")
    func exactResponseUnderContention() throws {
        let script = #"""
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            text = request["params"]["arguments"]["token"]
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],
                              "result":{"content":[{"type":"text","text":text}]}}), flush=True)
        """#
        let entry = MCPServerEntry(id: "stress-fixture", name: "stress-fixture",
                                   command: "/usr/bin/python3", isEnabled: true, args: ["-c", script])
        let session = try StdioMCPSession(server: entry, timeout: 4)
        defer { session.terminate() }
        let mismatches = Mutex<[Int]>([])
        DispatchQueue.concurrentPerform(iterations: 1_000) { index in
            do {
                let answer = try session.callTool(name: "echo", arguments: ["token": .string(String(index))])
                if answer == String(index) { return }
            } catch {
                // The index records both transport failures and wrong replies.
            }
            mismatches.withLock { $0.append(index) }
        }
        #expect(mismatches.withLock { $0 }.isEmpty)
    }

    private static func makeClosingSession(mode: String, stopMarker: URL? = nil) throws -> StdioMCPSession {
        let script = #"""
        import json, os, pathlib, select, signal, sys
        def stopped(*_):
            if sys.argv[2]:
                pathlib.Path(sys.argv[2]).touch()
            sys.exit(0)
        signal.signal(signal.SIGTERM, stopped)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
        request = json.loads(sys.stdin.readline())
        mode = sys.argv[1]
        if mode != "absent":
            response = json.dumps({"jsonrpc": "2.0", "id": request["id"],
                                  "result": {"content": [{"type": "text", "text": "last"}]}})
            os.write(1, (response + ("\n" if mode == "complete" else "")).encode())
        os.close(1)
        # Closing stdout is not process exit. Stay alive, but bound the fixture
        # lifetime even if the test fails before it can shut the session down.
        select.select([], [], [], 7)
        """#
        let entry = MCPServerEntry(id: "eof-fixture", name: "eof-fixture",
                                   command: "/usr/bin/python3", isEnabled: true,
                                   args: ["-c", script, mode, stopMarker?.path ?? ""])
        return try StdioMCPSession(server: entry, timeout: 4)
    }
}
