import Foundation
import Synchronization
import Testing

@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Project code graph — indexing entry points", .timeLimit(.minutes(1)))
struct ProjectCodeGraphWiringTests {
    private final class GraphProbe: Sendable {
        let pending = Mutex<[@Sendable () -> Void]>([])
        let updates = Mutex<[String]>([])

        func drain() -> [String] {
            let operations = pending.withLock { operations in
                let collected = operations
                operations.removeAll()
                return collected
            }
            operations.forEach { $0() }
            return updates.withLock { paths in
                let collected = paths
                paths.removeAll()
                return collected
            }
        }
    }

    private func afterIndexWork(_ state: AppState) async {
        await withCheckedContinuation { continuation in
            state.projectIndexUpdateQueue.async { continuation.resume() }
        }
    }

    @Test("Open, changed event, and setting restart refresh only the active enabled project")
    func graphRefreshesOnOpenAndChanges() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("mycoder-graph-wiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let baseline = root.appendingPathComponent("Initial.swift")
        let changed = root.appendingPathComponent("Added.swift")
        try "func initialSymbol() {}".write(to: baseline, atomically: true, encoding: .utf8)

        let defaults = TestDefaults("code-graph-wiring")
        let probe = GraphProbe()
        let graph = CodeGraphAutoUpdater(
            enqueue: { _, operation in probe.pending.withLock { $0.append(operation) } },
            update: { path in probe.updates.withLock { $0.append(path) } }
        )
        let environment = AppEnvironment(internalModelDefaults: defaults, codeGraph: graph)
        let state = AppState(defaults: defaults, environment: environment)
        state.updateSettings {
            $0.indexRepositories = true
            $0.indexNewFolders = true
        }
        state.selectedWorkspace = Workspace(name: root.lastPathComponent, path: root.path)
        // Test the real indexing entry points, not OS delivery latency.
        // Watcher creation remains real; deliver fixture batches explicitly.
        state.projectFileIndexWatcher?.stop()
        await afterIndexWork(state)
        #expect(state.searchProjectFiles(query: "Initial.swift").map(\.path) == ["Initial.swift"])
        #expect(probe.drain() == [root.path])

        let originalGeneration = state.projectFileIndexGeneration
        try "func addedSymbol() {}".write(to: changed, atomically: true, encoding: .utf8)
        state.applyProjectFileIndexEvents(
            projectPath: root.path, generation: originalGeneration, changedPaths: [changed.path]
        )
        await afterIndexWork(state)
        #expect(state.searchProjectFiles(query: "Added.swift").map(\.path) == ["Added.swift"])
        #expect(probe.drain() == [root.path])

        state.applyProjectFileIndexEvents(
            projectPath: root.path, generation: originalGeneration, changedPaths: [changed.path]
        )
        await afterIndexWork(state)
        #expect(probe.drain().isEmpty, "An unchanged batch must not refresh the graph")

        state.updateSettings { $0.indexNewFolders = false }
        state.projectFileIndexWatcher?.stop()
        await afterIndexWork(state)
        let disabledGeneration = state.projectFileIndexGeneration
        #expect(disabledGeneration != originalGeneration)
        #expect(probe.drain().isEmpty)

        let disabled = root.appendingPathComponent("GraphDisabled.swift")
        try "func disabledSymbol() {}".write(to: disabled, atomically: true, encoding: .utf8)
        state.applyProjectFileIndexEvents(
            projectPath: root.path, generation: originalGeneration, changedPaths: [disabled.path]
        )
        await afterIndexWork(state)
        #expect(state.searchProjectFiles(query: "GraphDisabled.swift").isEmpty, "Old watcher must not write")

        state.applyProjectFileIndexEvents(
            projectPath: root.path, generation: disabledGeneration, changedPaths: [disabled.path]
        )
        await afterIndexWork(state)
        #expect(state.searchProjectFiles(query: "GraphDisabled.swift").map(\.path) == ["GraphDisabled.swift"])
        #expect(probe.drain().isEmpty, "File indexing remains enabled; only graph refresh is disabled")

        state.updateSettings { $0.indexNewFolders = true }
        state.projectFileIndexWatcher?.stop()
        await afterIndexWork(state)
        #expect(state.projectFileIndexGeneration != disabledGeneration)
        #expect(probe.drain() == [root.path])
    }
}
