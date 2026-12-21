import Foundation
import Testing
@testable import MyCoderServices

@Suite("Language-server startup ownership", .timeLimit(.minutes(1)))
struct LSPManagerConcurrencyTests {

    @Test("One real child per project while initialization is outstanding")
    func concurrentStartsShareOneProjectClient() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = Task { await fixture.connect(fixture.projectA) }
        let began = try await fixture.waitForMarker("start-", in: fixture.projectA)
        #expect(began)

        // Hold A's real initialize receipt while requests for the same owner
        // fan in, and verify that a different project is not held behind A.
        let peers = Task {
            await withTaskGroup(of: LSPClient?.self, returning: [LSPClient?].self) { group in
                for _ in 0..<12 { group.addTask { await fixture.connect(fixture.projectA) } }
                return await group.reduce(into: []) { $0.append($1) }
            }
        }
        let other = await fixture.connect(fixture.projectB)
        #expect(other != nil)
        try fixture.release(fixture.projectA)
        let original = await first.value
        let others = await peers.value
        #expect(original != nil)
        #expect(original !== other)
        #expect(others.count == 12)
        #expect(others.allSatisfy { $0 === original })
        let projectAStarts = try fixture.starts(in: fixture.projectA).count
        let projectBStarts = try fixture.starts(in: fixture.projectB).count
        #expect(projectAStarts == 1)
        #expect(projectBStarts == 1)

        // Shut down every returned child even in the baseline where the
        // manager forgot all but the last process for this project.
        for client in ([original, other] + others).compactMap({ $0 }) { await client.shutdown() }
        await fixture.manager.shutdownAll()
    }

    @Test("A handshake detached by shutdown cannot republish its client")
    func shutdownInvalidatesPendingStart() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = Task { await fixture.connect(fixture.projectA) }
        let began = try await fixture.waitForMarker("start-", in: fixture.projectA)
        #expect(began)
        await fixture.manager.shutdownAll()
        let stopped = try await fixture.waitForMarker("stop-", in: fixture.projectA)
        #expect(stopped, "The unfinished child must be told to exit before releasing its handshake")
        try fixture.release(fixture.projectA)
        let retired = await first.value
        #expect(retired == nil)

        let fresh = await fixture.connect(fixture.projectA)
        #expect(fresh != nil)
        #expect(fresh !== retired)
        let projectAStarts = try fixture.starts(in: fixture.projectA).count
        #expect(projectAStarts == 2)
        await fixture.manager.shutdownAll()
    }

    private struct Fixture: Sendable {
        let home: URL
        let projectA: URL
        let projectB: URL
        let manager: LSPManager

        init() throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-lsp-ownership-\(UUID())", isDirectory: true)
            home = dir
            projectA = dir.appendingPathComponent("a", isDirectory: true)
            projectB = dir.appendingPathComponent("b", isDirectory: true)
            manager = LSPManager(homeDirectory: dir)
            do {
                for project in [projectA, projectB] {
                    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
                }
                try release(projectB)
                let script = dir.appendingPathComponent("lsp_fixture.py")
                try Self.script.write(to: script, atomically: true, encoding: .utf8)
                try LSPRegistryManager.save([
                    InstalledLSPRecord(id: "lifecycle-fixture", version: "1", installedAt: Date(), source: .mimo,
                                       isEnabled: true, command: "/usr/bin/python3", args: [script.path],
                                       languages: ["swift"])
                ], homeDirectory: dir)
            } catch {
                remove()
                throw error
            }
        }

        func connect(_ project: URL) async -> LSPClient? {
            await manager.client(forPath: project.appendingPathComponent("main.swift").path,
                                 projectRoot: project.path)
        }

        func starts(in project: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: project.path).filter { $0.hasPrefix("start-") }
        }

        func waitForMarker(_ prefix: String, in project: URL) async throws -> Bool {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            repeat {
                let files = try FileManager.default.contentsOfDirectory(atPath: project.path)
                if files.contains(where: { $0.hasPrefix(prefix) }) { return true }
                guard clock.now < deadline else { return false }
                try await clock.sleep(for: .milliseconds(10))
            } while true
        }

        func release(_ project: URL) throws {
            try Data().write(to: project.appendingPathComponent("release"), options: .atomic)
        }

        func remove() {
            // Fixture shutdown is bounded even if a failed assertion aborts a
            // test: waiting children stop if their synthetic project is gone.
            try? FileManager.default.removeItem(at: home)
        }

        static let script = #"""
        import json, os, pathlib, select, signal, sys, time

        stdin, stdout = sys.stdin.buffer, sys.stdout.buffer
        project = os.getcwd()

        def stopped(*_):
            pathlib.Path("stop-" + str(os.getpid())).touch()
            sys.exit(0)

        signal.signal(signal.SIGTERM, stopped)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
        while True:
            header = stdin.readline()
            if not header:
                break
            length = int(header.split(b":", 1)[1])
            if stdin.readline() != b"\r\n":
                break
            message = json.loads(stdin.read(length))
            method = message.get("method")
            if method == "exit":
                break
            if method == "initialize":
                pathlib.Path("start-" + str(os.getpid())).touch()
                deadline = time.monotonic() + 8
                while not pathlib.Path("release").exists():
                    if time.monotonic() >= deadline or not os.path.isdir(project):
                        sys.exit(2)
                    readable, _, _ = select.select([stdin], [], [], 0.01)
                    if readable and not stdin.peek(1):
                        stopped()
            if "id" in message:
                result = {"capabilities": {}} if method == "initialize" else None
                body = json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}).encode()
                stdout.write(b"Content-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body)
                stdout.flush()
        """#
    }
}
