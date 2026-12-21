import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Git remains busy until the last operation ends")
struct AppStateGitBusyBehaviorTests {
    private enum StubError: LocalizedError {
        case commit, push

        var errorDescription: String? {
            switch self {
            case .commit: return "fixture commit failed"
            case .push: return "fixture push failed"
            }
        }
    }

    @Test("A failed commit or push does not clear another operation", arguments: [false, true])
    func overlapKeepsGitBusy(commitFinishesFirst: Bool) async throws {
        let state = AppState(defaults: TestDefaults("git-busy-overlap"))
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("unused-git-fixture-" + UUID().uuidString).path
        state.gitRepositoryPath = repo
        let commit = RunnerGate()
        let push = RunnerGate()
        state.gitCommitRunner = { path, message in
            #expect(path == repo)
            #expect(message == "fixture")
            await commit.enter()
            throw StubError.commit
        }
        state.gitPushRunner = { path in
            #expect(path == repo)
            await push.enter()
            throw StubError.push
        }
        #expect(!state.isGitBusy)
        let committing = Task { await state.commitGitChanges(message: "fixture") }
        let pushing = Task { await state.pushGitChanges() }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if await commit.entered, await push.entered { break }
            // Runner gates, not elapsed time, control the ordering.
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard await commit.entered, await push.entered else {
            await commit.release()
            await push.release()
            _ = await committing.value
            await pushing.value
            Issue.record("Both injected runners must enter before either is released")
            return
        }
        #expect(state.isGitBusy)
        #expect(state.gitBusyCount == 2)

        if commitFinishesFirst {
            await commit.release()
            #expect(await committing.value == false)
            #expect(state.gitStatusMessage == StubError.commit.errorDescription)
        } else {
            await push.release()
            await pushing.value
            #expect(state.gitStatusMessage == StubError.push.errorDescription)
        }
        #expect(state.isGitBusy)
        #expect(state.gitBusyCount == 1)

        await commit.release()
        await push.release()
        #expect(await committing.value == false)
        await pushing.value
        #expect(state.gitStatusMessage == (commitFinishesFirst ? StubError.push : .commit).errorDescription)
        #expect(!state.isGitBusy)
        #expect(state.gitBusyCount == 0)
    }

    private actor RunnerGate {
        private(set) var entered = false
        private var released = false
        private var parked: CheckedContinuation<Void, Never>?

        func enter() async {
            entered = true
            guard !released else { return }
            await withCheckedContinuation { parked = $0 }
        }

        func release() {
            released = true
            parked?.resume()
            parked = nil
        }
    }
}
