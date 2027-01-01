import Darwin
import Foundation
import Testing
import MyCoderCore
import MyCoderServices

/// Actual process lifecycle, not a mocked list. Explicit opt-in, no provider,
/// no filesystem mutation, no ambient shell profile, and bounded process life.
@Suite("Owned physical terminal lifecycle", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_TERMINAL_PHYSICAL"] == "1"))
struct BackgroundTerminalOwnerLifecycleTests {
    @Test("A real process appears only in its chat, and stopping it leaves the sibling alive")
    func physicalOutputAndStopStayOwned() async throws {
        let work = try requirePrivateShellRoot()
        let center = BackgroundCommandCenter()
        let a = "terminal-owner-a", b = "terminal-owner-b"
        let markerA = "MYCODER_TERMINAL_OWNER_A", markerB = "MYCODER_TERMINAL_OWNER_B"
        try #require(await center.activeSnapshot(sessionID: a).isEmpty)
        try #require(await center.activeSnapshot(sessionID: b).isEmpty)
        var started: [String] = []
        do {
            let first = await center.start(command: #"printf '%s\n' 'MYCODER_TERMINAL_OWNER_A'; exec /bin/sleep 20"#,
                workingDirectory: work, sessionID: a, timeoutSeconds: 25)
            started.append(first)
            let second = await center.start(command: #"printf '%s\n' 'MYCODER_TERMINAL_OWNER_B'; exec /bin/sleep 20"#,
                workingDirectory: work, sessionID: b, timeoutSeconds: 25)
            started.append(second)
            try await requireLiveMarker(center, id: first, marker: markerA)
            try await requireLiveMarker(center, id: second, marker: markerB)
            try #require(await center.activeSnapshot(sessionID: a).map(\.id) == [first])
            try #require(await center.activeSnapshot(sessionID: b).map(\.id) == [second])

            await center.cancel(id: first)
            // exec replaced the shell with /bin/sleep, so the Process-owned PID
            // is the sleeping child itself, not a shell or shared group.
            let retired = try #require(await center.awaitCompletion(id: first, timeoutSeconds: 5))
            #expect(retired.state == .terminated && retired.outputSettled)
            #expect(retired.output.contains(markerA) && !retired.output.contains(markerB))
            #expect(retired.exitCode == -15)
            #expect(await center.activeSnapshot(sessionID: a).isEmpty)
            try #require(await center.activeSnapshot(sessionID: b).map(\.id) == [second])
            try #require(await center.task(id: second)?.state == .running)

            await center.cancel(id: second)
            let stopped = try #require(await center.awaitCompletion(id: second, timeoutSeconds: 5))
            #expect(stopped.state == .terminated && stopped.outputSettled)
            #expect(stopped.output.contains(markerB) && !stopped.output.contains(markerA))
            #expect(await center.activeTasks().isEmpty)
            #expect(await center.snapshot(sessionID: a).map(\.id) == [first])
            #expect(await center.snapshot(sessionID: b).map(\.id) == [second])
        } catch {
            // Keep the owned processes bounded even after a failing requirement.
            await cleanup(center, ids: started)
            throw error
        }
        await cleanup(center, ids: started)
    }

    private func requireLiveMarker(_ center: BackgroundCommandCenter, id: String, marker: String) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            let snapshot = try #require(await center.task(id: id))
            try #require(snapshot.state == .running, "Process did not stay running for its live-output receipt")
            if snapshot.liveOutput.contains(marker) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let snapshot = try #require(await center.task(id: id))
        try #require(snapshot.state == .running && snapshot.liveOutput.contains(marker),
                     "A registered task alone is not proof of a real live child")
    }

    private func cleanup(_ center: BackgroundCommandCenter, ids: [String]) async {
        for id in ids { await center.cancel(id: id) }
        for id in ids { _ = await center.awaitCompletion(id: id, timeoutSeconds: 5) }
    }

    /// Before any real shell spawn, establish exact exclusive test selection and
    /// physical private shell home/work directories. The narrow command path has
    /// no Foundation home, preference or DB operation; only inherited shell env.
    private func requirePrivateShellRoot() throws -> String {
        let env = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
        try #require(env["MYCODER_SCOPED_TEST_TARGET"] == "MyCoderServicesTests")
        try #require(env["MYCODER_LIVE_TESTS"] == "0" && env["MIMO_LIVE_TESTS"] == "0")
        try #require(env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        let exactFilter = "BackgroundTerminalOwnerLifecycleTests/physicalOutputAndStopStayOwned"
        try #require(filters(CommandLine.arguments) == [exactFilter])
        let home = try privateDirectory(env["HOME"])
        let work = try privateDirectory(env["MYCODER_TEST_TMP"])
        let root = try privateDirectory(physicalParent(of: work))
        try #require(physicalParent(of: root) == "/private/tmp")
        try #require(physicalParent(of: home) == root && home != work)
        let shellHome = try privateDirectory(env["ZDOTDIR"])
        let shellTemp = try privateDirectory(env["TMPDIR"])
        try #require(shellHome == home && shellTemp == work)
        if let declaredFoundationHome = env["CFFIXED_USER_HOME"] {
            // Validate the declared path only. This fixture neither creates an
            // AppState/DB nor opens a CF preference domain.
            let declared = try privateDirectory(declaredFoundationHome)
            try #require(declared == home)
        }
        // A noninteractive /bin/zsh only reads zshenv here. Refuse an ambient
        // global startup file or any synthetic home's startup file, even a dangling symlink.
        try #require(missing("/etc/zshenv") && missing(home + "/.zshenv"))
        return work
    }

    /// POSIX spelling is authoritative. Foundation may canonicalize a parent
    /// named /private/tmp back to /tmp; only the OS's known /tmp alias is allowed.
    private func physicalParent(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return nil }
        return String(path[..<slash])
    }

    private func privateDirectory(_ raw: String?) throws -> String {
        let path = try #require(raw)
        let lexical = path.hasSuffix("/") ? String(path.dropLast()) : path
        let declared = lexical.hasPrefix("/tmp/") ? "/private" + lexical : lexical
        try #require(declared.hasPrefix("/private/tmp/"))
        // Resolve the original environment spelling. Any other path alias,
        // dot segment, duplicate slash or intermediate symlink fails equality.
        let pointer = try #require(path.withCString { realpath($0, nil) })
        defer { free(pointer) }
        let resolved = String(cString: pointer)
        try #require(resolved == declared, "Fixture directories must be physical, aside from the system /tmp alias")
        var info = stat()
        try #require(declared.withCString { lstat($0, &info) } == 0)
        try #require((info.st_mode & S_IFMT) == S_IFDIR)
        try #require((info.st_mode & 0o777) == 0o700)
        try #require(info.st_uid == geteuid() && getuid() == geteuid() && geteuid() != 0)
        return declared
    }

    private func missing(_ path: String) -> Bool {
        var metadata = stat()
        let result = path.withCString { lstat($0, &metadata) }
        return result != 0 && errno == ENOENT
    }

    private func filters(_ arguments: [String]) -> [String] {
        arguments.enumerated().compactMap { index, argument in
            if argument == "--filter", index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix("--filter=") { return String(argument.dropFirst("--filter=".count)) }
            return nil
        }
    }
}
