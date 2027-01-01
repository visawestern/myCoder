import Foundation
import Testing
@testable import MyCoderCore

@MainActor
@Suite("BoundedProcessRunner")
struct BoundedProcessRunnerTests {
    @Test("вывод 200 КБ не вешает процесс")
    func largeOutput() throws {
        let fixture = try OwnedCoreFixtureDirectory.make()
        defer { fixture.remove() }
        let r = BoundedProcessRunner.run(executable: "/bin/sh",
            arguments: ["-c", "/usr/bin/head -c 200000 /dev/zero | /usr/bin/tr '\\0' 'x'"],
            workingDirectory: fixture.root.path, timeout: 10)
        #expect(!r.timedOut)
        #expect(r.exitCode == 0)
        #expect(r.stdout.utf8.count == 200_000)
    }

    @Test("таймаут убивает процесс")
    func timeout() throws {
        let fixture = try OwnedCoreFixtureDirectory.make()
        defer { fixture.remove() }
        let r = BoundedProcessRunner.run(executable: "/bin/sleep", arguments: ["30"],
            workingDirectory: fixture.root.path, timeout: 1)
        #expect(r.timedOut)
        #expect(r.exitCode == 124)
    }

    @Test("вывод 3 МБ обрезается до лимита")
    func truncation() throws {
        let fixture = try OwnedCoreFixtureDirectory.make()
        defer { fixture.remove() }
        let r = BoundedProcessRunner.run(executable: "/bin/sh",
            arguments: ["-c", "/usr/bin/head -c 3000000 /dev/zero | /usr/bin/tr '\\0' 'x'"],
            workingDirectory: fixture.root.path, timeout: 10)
        #expect(r.truncated)
        #expect(r.stdout.utf8.count <= BoundedProcessRunner.maxStreamBytes)
    }

    @Test("Interleaved output keeps independent byte limits and a sticky truncation flag",
          arguments: [(3, 4), (5, 4), (4, 7)])
    func independentStreamCaps(lengths: (Int, Int)) {
        let (stdoutBytes, stderrBytes) = lengths
        let cap = 4
        var captured = BoundedProcessRunner.CapturedStreams()
        captured.append(Data([111]), standardError: false, limit: cap)
        captured.append(Data([101]), standardError: true, limit: cap)
        captured.append(Data(repeating: 111, count: stdoutBytes - 1), standardError: false, limit: cap)
        captured.append(Data(repeating: 101, count: stderrBytes - 1), standardError: true, limit: cap)
        #expect(captured.stdout == Data(repeating: 111, count: min(stdoutBytes, cap)))
        #expect(captured.stderr == Data(repeating: 101, count: min(stderrBytes, cap)))
        #expect(captured.truncated == (stdoutBytes > cap || stderrBytes > cap))
    }

    @Test("Fast child exit drains the last bytes from both busy pipes",
          arguments: [(35_333, 750_677), (999_999, 1_000_000), (1_000_001, 1_000_000)])
    func drainsBusyPipes(lengths: (Int, Int)) throws {
        let fixture = try OwnedCoreFixtureDirectory.make()
        defer { fixture.remove() }
        let (stdoutBytes, stderrBytes) = lengths
        let body = #"""
        BEGIN {
            for (i = 0; i < 4096; i++) { out = out "o"; err = err "e" }
            while (o > 0 || e > 0) {
                if (o > 0) { printf "%s", substr(out, 1, o); o -= 4096 }
                if (e > 0) { printf "%s", substr(err, 1, e) > "/dev/stderr"; e -= 4096 }
            }
        }
        """#
        let r = BoundedProcessRunner.run(executable: "/usr/bin/awk",
            arguments: ["-v", "o=\(stdoutBytes)", "-v", "e=\(stderrBytes)", body],
            workingDirectory: fixture.root.path, timeout: 10)
        let cap = BoundedProcessRunner.maxStreamBytes
        #expect(r.launchError == nil && !r.timedOut && r.exitCode == 0)
        #expect(r.stdout == String(repeating: "o", count: min(stdoutBytes, cap)))
        #expect(r.stderr == String(repeating: "e", count: min(stderrBytes, cap)))
        #expect(r.truncated == (max(stdoutBytes, stderrBytes) > cap))
    }

    @Test("Failed launch discards the readers without reporting a timeout")
    func failedLaunch() throws {
        let fixture = try OwnedCoreFixtureDirectory.make()
        defer { fixture.remove() }
        let executable = fixture.root.appendingPathComponent("absent-\(UUID().uuidString)").path
        let r = BoundedProcessRunner.run(executable: executable, arguments: [],
            workingDirectory: fixture.root.path, timeout: 10)
        #expect(r.launchError != nil && !r.timedOut && r.exitCode == -1)
        #expect(r.stdout.isEmpty && r.stderr.isEmpty && !r.truncated)
    }
}
