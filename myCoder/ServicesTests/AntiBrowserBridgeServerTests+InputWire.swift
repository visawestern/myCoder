import Foundation
import Testing
@testable import MyCoderServices

extension AntiBrowserBridgeServerTests {
    // Runs only in the suite's private IPv4 loopback fake, not AntiBrowser.
    static let inputWirePython = #"""
        switched = False

        def wait_release(self):
            deadline = time.monotonic() + 6
            while not Path(sys.argv[1] + ".release").exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            return Path(sys.argv[1] + ".release").exists()

        def wire_tabs(self):
            if MODE == "action-cancel" and not self.wait_release():
                return (503, {"error": "test_release_timeout"})
            key = "chat-1"
            if MODE == "action-wrong" or H.switched:
                key = "chat-2"
            if MODE == "action-byte-mismatch":
                key = "caf" + chr(233)
            flag = 1 if MODE == "action-malformed" else True
            rows = [{"key": key, "active": flag}, {"key": "background", "active": False}]
            if MODE == "action-duplicate":
                rows.append({"key": "chat-1", "active": True})
            return (200, {"tabs": rows})

        page_urls = {}

        def wire_post(self, path, body):
            # Mirror direct creation on navigate, with explicit legacy no_tab
            # responses in the compatibility cases only. A ready reply here
            # is synthetic; it cannot attest actual navigation commitment.
            if (MODE == "wire" or MODE.startswith("nav-")) and path == "/page/navigate":
                key = body.get("tab_key")
                url = body.get("url")
                if MODE == "nav-bad-fail":
                    return (400, {"error": {"code": "bad_request", "message": "not a no_tab recovery case"}})
                if MODE == "nav-invalid-ack":
                    H.page_urls[key] = url
                    return (200, {"ok": 1})
                if MODE == "nav-recover" and key not in self.recovered:
                    return (400, {"error": {"code": "no_tab"}})
                if MODE == "nav-recover-flat" and key not in self.recovered:
                    return (404, {"error": "no_tab"})
                if not key or not url or url.startswith("http://broken"):
                    return (200, {"ok": False})
                H.page_urls[key] = url
                return (200, {"ok": True})
            if (MODE == "wire" or MODE.startswith("nav-")) and path == "/page/state":
                key = body.get("tab_key")
                if key not in H.page_urls:
                    return (404, {"error": "no_tab"})
                return (200, {"url": H.page_urls[key], "ready": "complete"})
            if MODE == "wire-drain" and path == "/page/screenshot" and not self.wait_release():
                return (503, {"error": "test_release_timeout"})
            if MODE == "action-switch" and path == "/act/click":
                H.switched = True
            if MODE == "action-refuse" and path == "/act/click":
                return (200, {"ok": False})
            if MODE == "action-auth" and path == "/act/click":
                if self.headers.get("X-AntiBrowser-Token") != "fixture-new":
                    state = Path(sys.argv[1]).parent / "profile" / "Local State"
                    state.write_text(json.dumps({"antibrowser": {"agent_api": {"token": "fixture-new"}}}))
                    return (401, {"error": {"code": "unauthorized"}})
            if MODE == "action-scroll" and path == "/act/scroll":
                if set(body) != {"dx", "dy"} or any(type(body[k]) is not int for k in body):
                    return (400, {"error": "expected_integer_deltas"})
    """#

    private struct InputRecord: Decodable {
        let method: String
        let path: String
        let token: String
        let released: Bool
        var operation: String { "\(method) \(path)" }
    }

    private func inputWireFile(_ server: Server, _ suffix: String) -> URL {
        server.directory.appendingPathComponent("port.txt." + suffix)
    }

    private func inputWireLines(_ server: Server) throws -> [Data] {
        let log = try String(contentsOf: inputWireFile(server, "calls"), encoding: .utf8)
        return log.split(separator: "\n").map { Data($0.utf8) }
    }

    private func inputRecords(_ server: Server) throws -> [InputRecord] {
        try inputWireLines(server).map { try JSONDecoder().decode(InputRecord.self, from: $0) }
    }

    private func inputBody(_ server: Server, index: Int) throws -> [String: Any] {
        let calls = try inputWireLines(server)
        try #require(calls.indices.contains(index))
        let json = try JSONSerialization.jsonObject(with: calls[index]) as? [String: Any]
        return try #require(json?["body"] as? [String: Any])
    }

    private func waitForFirstWireRequest(_ server: Server) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (try? inputWireLines(server).isEmpty) != false, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require((try? inputWireLines(server).isEmpty) == false)
    }

    @Test("Selector click uses exact keyed read, active check and native coordinate body")
    func selectorClickWire() async throws {
        let server = try startServer(mode: "action-accept")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port)
        try await bridge.click(selector: "#accept")
        #expect(try inputRecords(server).map(\.operation) ==
                ["POST /page/evaluate", "GET /tabs", "POST /act/click"])
        let read = try inputBody(server, index: 0)
        #expect(Set(read.keys) == ["tab_key", "script"])
        #expect(read["tab_key"] as? String == "chat-1")
        #expect((read["script"] as? String)?.contains("#accept") == true)
        #expect(try inputBody(server, index: 2) as? [String: Double] == ["x": 10, "y": 20])
    }

    @Test("Unknown, byte-mismatched, duplicate or wrongly typed active tab sends no native input",
          arguments: ["action-wrong", "action-byte-mismatch", "action-duplicate", "action-malformed"])
    func refusesUntargetableInput(mode: String) async throws {
        let server = try startServer(mode: mode)
        defer { stop(server) }
        let key = mode == "action-byte-mismatch" ? "cafe\u{301}" : "chat-1"
        let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: server.port)
        do {
            try await bridge.clickAt(x: 10, y: 20)
            Issue.record("Native action succeeded without an exact active tab")
        } catch {
            #expect((error as NSError).domain == "AntiBrowserBridge")
            #expect((error as NSError).code == 21)
        }
        #expect(try inputRecords(server).map(\.operation) == ["GET /tabs"])
    }

    @Test("Stop does not send Escape after another tab becomes active")
    func stopRechecksActiveTab() async throws {
        let server = try startServer(mode: "action-switch")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port)
        do {
            try await bridge.stopGeneration()
            Issue.record("Stop sent input after the active tab changed")
        } catch {
            #expect((error as NSError).code == 21)
        }
        #expect(try inputRecords(server).map(\.operation) ==
                ["POST /page/evaluate", "GET /tabs", "POST /act/click", "GET /tabs"])
        #expect(try inputBody(server, index: 2) as? [String: Double] == ["x": 5, "y": 6])
    }

    @Test("A refused action is not replayed using a changed profile token")
    func noActionReplayAfterAuthRefusal() async throws {
        let server = try startServer(mode: "action-auth")
        defer { stop(server) }
        let profile = server.directory.appendingPathComponent("profile", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        let state = profile.appendingPathComponent("Local State")
        try #"{"antibrowser":{"agent_api":{"token":"fixture-old"}}}"#
            .write(to: state, atomically: true, encoding: .utf8)
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port, profileDir: profile)
        bridge.engineBootstrap = nil
        do {
            try await bridge.clickAt(x: 10, y: 20)
            Issue.record("Action was unexpectedly replayed after the authentication refusal")
        } catch {
            #expect(AntiBrowserAutomationBridge.apiFailure(of: error)?.status == 401)
        }
        let calls = try inputRecords(server)
        #expect(calls.map(\.operation) == ["GET /tabs", "POST /act/click"])
        #expect(calls.map(\.token) == ["fixture-old", "fixture-old"])
        #expect(try String(contentsOf: state, encoding: .utf8).contains("fixture-new"))
    }

    @Test("An action error with HTTP 200 is not treated as confirmed success")
    func requiresActionAcknowledgment() async throws {
        let server = try startServer(mode: "action-refuse")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port)
        do {
            try await bridge.clickAt(x: 10, y: 20)
            Issue.record("Action was reported successful without an affirmative acknowledgement")
        } catch {
            #expect((error as NSError).code == 22)
        }
        #expect(try inputRecords(server).map(\.operation) == ["GET /tabs", "POST /act/click"])
    }

    @Test("Fractional scroll accumulates before an exact integer wire action")
    func fractionalScrollWire() async throws {
        let server = try startServer(mode: "action-scroll")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port)
        try await bridge.scrollBy(dx: 0, dy: -0.0)
        try await bridge.scrollBy(dx: 0.3, dy: -0.3)
        try await bridge.scrollBy(dx: 0.3, dy: -0.3)
        #expect(!FileManager.default.fileExists(atPath: inputWireFile(server, "calls").path))
        try await bridge.scrollBy(dx: 0.4, dy: -0.4)
        do {
            try await bridge.scrollBy(dx: .infinity, dy: 0)
            Issue.record("Unrepresentable delta was accepted")
        } catch {
            #expect((error as NSError).code == 23)
        }
        #expect(try inputRecords(server).map(\.operation) == ["GET /tabs", "POST /act/scroll"])
        #expect(try inputBody(server, index: 1) as? [String: Int] == ["dx": 1, "dy": -1])
    }

    @Test("Cancellation while checking the active tab produces no action")
    func stopBeforeNativeInput() async throws {
        let server = try startServer(mode: "action-cancel")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: server.port)
        let call = Task { @MainActor in try await bridge.clickAt(x: 10, y: 20) }
        defer { call.cancel() }
        try await waitForFirstWireRequest(server)
        call.cancel()
        try Data().write(to: inputWireFile(server, "release"), options: .atomic)
        do {
            try await call.value
            Issue.record("Cancelled input unexpectedly returned success")
        } catch {
            let code = (error as NSError).code
            #expect(error is CancellationError || code == NSURLErrorCancelled)
        }
        #expect(try inputRecords(server).map(\.operation) == ["GET /tabs"])
    }

    @Test("Closing waits for admitted screenshot before exact retirement and blocks late requests")
    func closeDrainsPhysicalPageRequest() async throws {
        let server = try startServer(mode: "wire-drain")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(tabKey: "close-me", apiPort: server.port)
        let screenshot = Task { @MainActor in try await bridge.screenshotFrame() }
        defer { screenshot.cancel() }
        try await waitForFirstWireRequest(server)
        let close = Task { @MainActor in try await bridge.closeTab() }
        // The fake can serve close concurrently. It records whether the
        // earlier physical request had been released when close reached it.
        try await Task.sleep(for: .milliseconds(100))
        try Data().write(to: inputWireFile(server, "release"), options: .atomic)
        let frame = try await screenshot.value
        try await close.value
        #expect(frame.data == Data("ABC".utf8))
        await #expect(throws: CancellationError.self) { _ = try await bridge.screenshotFrame() }
        let records = try inputRecords(server)
        #expect(records.map(\.operation) == ["POST /page/screenshot", "POST /tabs/close"])
        #expect(records.last?.released == true)
        #expect(try inputBody(server, index: 1) as? [String: String] == ["tab_key": "close-me"])
    }

    @Test("Queued input stays bound to its original endpoint configuration")
    func queuedInputRejectsSameAddressReconfiguration() async throws {
        let firstServer = try startServer(mode: "action-cancel")
        defer { stop(firstServer) }
        let queuedServer = try startServer(mode: "action-accept")
        defer { stop(queuedServer) }

        let firstBridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: firstServer.port)
        let profile = queuedServer.directory.appendingPathComponent("profile", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        try #"{"antibrowser":{"agent_api":{"token":"fixture-token"}}}"#
            .write(to: profile.appendingPathComponent("Local State"), atomically: true, encoding: .utf8)
        let queuedBridge = AntiBrowserAutomationBridge(tabKey: "chat-1", apiPort: queuedServer.port,
                                                       profileDir: profile)
        queuedBridge.engineBootstrap = nil
        let first = Task { @MainActor in try await firstBridge.clickAt(x: 10, y: 20) }
        defer { first.cancel() }
        try await waitForFirstWireRequest(firstServer)

        // The first request is physically held inside the mock before its
        // active witness is returned. The second task starts on MainActor;
        // its first suspension must be before acquiring the app-local permit.
        var entered = false
        let queued = Task { @MainActor in
            entered = true
            try await queuedBridge.clickAt(x: 30, y: 40)
        }
        defer { queued.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !entered, ContinuousClock.now < deadline { await Task.yield() }
        try #require(entered)
        #expect(!FileManager.default.fileExists(atPath: inputWireFile(queuedServer, "calls").path))
        queuedBridge.configure(apiPort: queuedServer.port, profileDir: profile)
        try Data().write(to: inputWireFile(firstServer, "release"), options: .atomic)

        try await first.value
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(try inputRecords(firstServer).map(\.operation) == ["GET /tabs", "POST /act/click"])
        #expect(!FileManager.default.fileExists(atPath: inputWireFile(queuedServer, "calls").path))
    }
}
