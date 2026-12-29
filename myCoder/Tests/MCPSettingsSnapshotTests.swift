import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Lazy MCP settings")
struct MCPSettingsSnapshotTests {
    @Test func distinctRequirementsRunOnceOffMain() async throws {
        let catalog = try await MCPSettingsSnapshot.catalog()
        let requirements = catalog.mcpServers.flatMap(\.requirementIDs)
        var seen: [String] = []
        let checks = try await MCPSettingsSnapshot.checks(requirements + ["node>=18", "node>=18"]) { item in
            #expect(!Thread.isMainThread)
            seen.append(item)
            return AgentDependencyResolver.CheckResult(requirement: item, kind: .runtime(binary: "node", constraint: nil),
                                                       isSatisfied: true, detail: item)
        }
        #expect(Set(checks.keys) == Set(requirements + ["node>=18"]))
        #expect(seen.count == checks.count)
    }

    @Test func cancellationDiscardsInProgressProbeAndStopsRemainingWork() async {
        let child = Task {
            _ = try await MCPSettingsSnapshot.checks(["node", "python3"]) { item in
                #expect(item == "node")
                withUnsafeCurrentTask { $0?.cancel() }
                return AgentDependencyResolver.CheckResult(requirement: item, kind: .runtime(binary: item, constraint: nil),
                                                           isSatisfied: false, detail: item)
            }
        }
        do {
            try await child.value
            Issue.record("Cancelled checks should never publish a snapshot")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test func installedRowsAndLibraryUseSameSnapshot() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = MyCoderPaths.mcpConfigURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record(error) }
        }
        try Data(#"{"mcpServers":{"fixture":{"command":"noop","disabled":true}}}"#.utf8).write(to: config)
        let result = await MCPSettingsSnapshot.load(home: home)
        let initial = try #require(result)
        #expect(initial.servers.first?.isEnabled == false)
        try Data("{}".utf8).write(to: config)
        #expect(initial.installed.contains("fixture"))
        let refreshed = await MCPSettingsSnapshot.load(home: home)
        #expect(refreshed?.installed.isEmpty == true)
    }

    @Test func registryHitsCannotReleaseOtherProbeSlots() {
        let session = MCPHealthSession()
        for name in ["one", "two", "three"] { #expect(session.beginCheck(name)) }
        session.update("cached", .healthy)
        #expect(!session.beginCheck("four"))
        session.cancelCheck("one")
        #expect(session.cachedStatus(for: "one") == nil)
        #expect(session.beginCheck("four"))
    }
}
