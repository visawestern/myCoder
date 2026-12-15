import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Аудит 2026-12-11, F09: параллельные воркеры одновременно применяли патчи
/// в один checkout. Слияния в один репозиторий должны идти строго по одному.
@MainActor
@Suite("Worktree workers — слияния идут по одному")
struct WorktreeMergeSerializationTests {

    @MainActor
    final class Recorder {
        var active = 0
        var maxActive = 0
        var finished = 0
    }

    @Test("Два слияния в один репозиторий не пересекаются")
    func mergesIntoOneRepositoryAreSerialized() async {
        let coordinator = WorktreeWorkerCoordinator()
        let repo = URL(fileURLWithPath: "/tmp/repo-\(UUID().uuidString)")
        let recorder = Recorder()
        let operation: () async -> WorktreeMergeResult = { @MainActor in
            recorder.active += 1
            recorder.maxActive = max(recorder.maxActive, recorder.active)
            try? await Task.sleep(nanoseconds: 20_000_000)
            recorder.active -= 1
            recorder.finished += 1
            return .merged
        }

        let first = Task { @MainActor in await coordinator.serializedMerge(repoRoot: repo, operation) }
        let second = Task { @MainActor in await coordinator.serializedMerge(repoRoot: repo, operation) }
        let results = [await first.value, await second.value]

        #expect(results == [.merged, .merged])
        #expect(recorder.maxActive == 1)
        #expect(recorder.finished == 2)
    }
}
